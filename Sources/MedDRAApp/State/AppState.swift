import AppKit
import Foundation
import MedDRACore
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct UITermPage: Sendable {
    let items: [MedDRATerm]
    let total: Int
    static let empty = UITermPage(items: [], total: 0)
    init(items: [MedDRATerm], total: Int) { self.items = items; self.total = total }
    init(_ page: TermPage) { self.items = page.items; self.total = page.total }
}

struct UIBuildProgress {
    let stage: String
    let fraction: Double
}

struct UISuggestionProgress {
    let completed: Int
    let total: Int
}

// MARK: - Search Workspace State
@MainActor
@Observable
final class SearchState {
    var mode: SearchMode = .clinical
    var query: String = ""
    var options: SearchOptions = SearchOptions()
    var advFirstText: String = ""
    var advFirstOp: TextOperator = .contains
    var advBoolOp: BooleanOperator = .and
    var advSecondText: String = ""
    var advSecondOp: TextOperator = .contains

    var response: SearchResponse?
    var advancedHits: [MedDRATerm] = []
    var activeSelection: SearchSelection?
    var selectedTermID: String?
    var scrollRequest: ScrollRequest?
    var isSearching: Bool = false
    var isClinicalSearchFocused: Bool = false
    var hasExecutedAdvancedSearch: Bool = false
    var clinicalElapsedMs: Double = 0
    var advancedElapsedMs: Double = 0
    var socChoices: [MedDRATerm] = []

    var elapsedMs: Double {
        mode == .clinical ? clinicalElapsedMs : advancedElapsedMs
    }

    @ObservationIgnored var searchTask: Task<Void, Never>?
    @ObservationIgnored var searchGeneration: UInt64 = 0

    var displayedTerms: [MedDRATerm] {
        switch mode {
        case .clinical: return response?.hits.map(\.term) ?? []
        case .advanced: return advancedHits
        }
    }

    func selectHit(termID: String, scroll: Bool = false) {
        activeSelection = .hit(termID: termID)
        selectedTermID = termID
        if scroll {
            scrollRequest = ScrollRequest(targetID: "search:\(termID)")
        }
    }

    func selectCompoundCandidate(segmentIndex: Int, termID: String) {
        activeSelection = .compoundCandidate(segmentIndex: segmentIndex, termID: termID)
        selectedTermID = nil
    }

    func selectSMQ(code: UInt32) {
        activeSelection = .smq(code: code)
        selectedTermID = nil
    }

    func cancel() {
        searchTask?.cancel()
        searchTask = nil
    }

    func resetForDictionaryChange(reader: Mdx2Reader) {
        cancel()
        searchGeneration &+= 1
        socChoices = reader.roots()
        response = nil
        advancedHits = []
        activeSelection = nil
        selectedTermID = nil
        isSearching = false
        hasExecutedAdvancedSearch = false
        clinicalElapsedMs = 0
        advancedElapsedMs = 0
    }
}

// MARK: - Browse Workspace State (Flat Virtualized 5-level Tree + Ranked SMQ Single Source)
@MainActor
@Observable
final class BrowseState {
    var subMode: BrowseSubMode = .tree
    var includeNonCurrent: Bool = false
    var roots: [MedDRATerm] = []

    // Path-keyed tree state (eliminates multi-axial SOC expansion collisions & AnyView recursion)
    var expandedPathKeys: Set<String> = []
    var childrenPages: [String: UITermPage] = [:]
    var loadingPathKeys: Set<String> = []
    var selectedTreePathKey: String?
    var selectedTreeTerm: MedDRATerm?
    var activePathContext: HierarchyPath?
    var flattenedRows: [FlattenedTreeRow] = []
    var treeScrollRequest: ScrollRequest?
    var flashingTreePathKey: String?

    // Center drill-down grid / list & LLT sibling view
    var breadcrumb: [MedDRATerm] = []
    var breadcrumbPathKeys: [String] = []
    var gridPage: UITermPage?
    var gridOffset: Int = 0
    var gridViewMode: BrowseGridViewMode = .grid
    var showingLLTSiblingsParentPT: MedDRATerm?
    var highlightedSiblingLLTID: String?
    var centerScrollRequest: ScrollRequest?
    var childCountCache: [String: Int] = [:]
    var isLoadingGrid: Bool = false
    let pageSize: Int = 50

    // SMQ browsing (single source of truth shared with center SMQDetailView)
    var smqQuery: String = ""
    var smqHits: [SMQSearchHit] = []
    var smqList: [SMQ] { smqHits.map(\.smq) }
    var selectedSMQ: SMQ?
    var selectedSMQMemberKey: String?
    var smqScopeFilter: Int? = nil
    var smqCategoryFilter: String? = nil
    var smqMembersPage: SMQMemberPage?
    var smqMembersOffset: Int = 0
    var isLoadingSMQ: Bool = false
    var isLoadingSMQMembers: Bool = false
    var smqScrollRequest: ScrollRequest?
    var flashingSMQCode: UInt32?
    var smqOriginTerm: MedDRATerm?

    @ObservationIgnored private var treeGeneration: UInt64 = 0
    @ObservationIgnored private var gridGeneration: UInt64 = 0
    @ObservationIgnored private var smqListGeneration: UInt64 = 0
    @ObservationIgnored private var smqMembersGeneration: UInt64 = 0
    @ObservationIgnored private var revealTask: Task<Void, Never>?
    @ObservationIgnored private var smqTask: Task<Void, Never>?
    @ObservationIgnored private var smqMembersTask: Task<Void, Never>?
    @ObservationIgnored private var gridTask: Task<Void, Never>?
    @ObservationIgnored private var flashClearTask: Task<Void, Never>?
    @ObservationIgnored private var smqFlashClearTask: Task<Void, Never>?
    @ObservationIgnored private var countTask: Task<Void, Never>?

    func resetForDictionaryChange(reader: Mdx2Reader) {
        revealTask?.cancel()
        smqTask?.cancel()
        smqMembersTask?.cancel()
        gridTask?.cancel()
        flashClearTask?.cancel()
        smqFlashClearTask?.cancel()
        countTask?.cancel()
        treeGeneration &+= 1
        gridGeneration &+= 1
        smqListGeneration &+= 1
        smqMembersGeneration &+= 1

        expandedPathKeys.removeAll()
        childrenPages.removeAll()
        loadingPathKeys.removeAll()
        childCountCache.removeAll()
        selectedTreePathKey = nil
        selectedTreeTerm = nil
        activePathContext = nil
        flashingTreePathKey = nil
        breadcrumb.removeAll()
        breadcrumbPathKeys.removeAll()
        showingLLTSiblingsParentPT = nil
        highlightedSiblingLLTID = nil
        gridOffset = 0
        isLoadingGrid = false

        selectedSMQ = nil
        selectedSMQMemberKey = nil
        smqMembersPage = nil
        smqMembersOffset = 0
        smqHits = []
        smqOriginTerm = nil
        flashingSMQCode = nil
        isLoadingSMQMembers = false

        roots = reader.roots()
        rebuildFlattenedRows()
        let rootPage = UITermPage(items: Array(roots.prefix(pageSize)), total: roots.count)
        gridPage = rootPage
        prefetchChildCounts(for: rootPage.items, reader: reader)
        reloadSMQList(reader: reader)
    }

    func rebuildFlattenedRows() {
        var rows: [FlattenedTreeRow] = []
        rows.reserveCapacity(roots.count + expandedPathKeys.count * 12)

        func visit(node: MedDRATerm, chain: [MedDRATerm], depth: Int) {
            let key = TreeNodeInstanceID.makePathKey(chain: chain)
            let canExpand = node.level != .llt
            let isExpanded = expandedPathKeys.contains(key)
            let isLoading = loadingPathKeys.contains(key)
            let page = childrenPages[key]
            rows.append(
                FlattenedTreeRow(
                    id: key,
                    depth: depth,
                    chain: chain,
                    kind: .node(
                        term: node,
                        canExpand: canExpand,
                        isExpanded: isExpanded,
                        isLoading: isLoading,
                        loadedCount: page?.items.count ?? 0,
                        totalCount: page?.total ?? childCountCache[node.id]
                    )
                )
            )
            if isExpanded, let page {
                for child in page.items {
                    visit(node: child, chain: chain + [child], depth: depth + 1)
                }
                if page.items.count < page.total {
                    rows.append(
                        FlattenedTreeRow(
                            id: "\(key)#more",
                            depth: depth + 1,
                            chain: chain,
                            kind: .loadMore(
                                parentPathKey: key,
                                parentTerm: node,
                                shown: page.items.count,
                                total: page.total
                            )
                        )
                    )
                }
            }
        }

        for soc in roots {
            visit(node: soc, chain: [soc], depth: 0)
        }
        flattenedRows = rows
    }

    func toggleExpand(pathKey: String, node: MedDRATerm, reader: Mdx2Reader) {
        guard node.level != .llt else { return }
        if expandedPathKeys.contains(pathKey) {
            expandedPathKeys.remove(pathKey)
            rebuildFlattenedRows()
        } else {
            expandedPathKeys.insert(pathKey)
            rebuildFlattenedRows()
            if childrenPages[pathKey] == nil {
                loadChildren(pathKey: pathKey, of: node, offset: 0, reader: reader)
            }
        }
    }

    func expandAllChildren(pathKey: String, node: MedDRATerm, reader: Mdx2Reader) {
        guard node.level != .llt else { return }
        expandedPathKeys.insert(pathKey)
        rebuildFlattenedRows()
        if childrenPages[pathKey] == nil {
            loadChildren(pathKey: pathKey, of: node, offset: 0, reader: reader)
        }
    }

    func collapseSubtree(pathKey: String) {
        expandedPathKeys.remove(pathKey)
        let prefix = pathKey + "/"
        expandedPathKeys = expandedPathKeys.filter { !$0.hasPrefix(prefix) }
        rebuildFlattenedRows()
    }

    func loadChildren(pathKey: String, of node: MedDRATerm, offset: Int, reader: Mdx2Reader) {
        guard node.level != .llt else { return }
        let includeNC = includeNonCurrent
        let size = pageSize
        let gen = treeGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        loadingPathKeys.insert(pathKey)
        rebuildFlattenedRows()

        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.children(of: node, offset: offset, limit: size, includeNonCurrent: includeNC)
            }.value
            await MainActor.run {
                guard self.treeGeneration == gen,
                      DictionaryIdentity(reader: reader) == expectedIdentity else { return }
                self.loadingPathKeys.remove(pathKey)
                self.childCountCache[node.id] = page.total
                if offset == 0 {
                    self.childrenPages[pathKey] = UITermPage(page)
                } else if let existing = self.childrenPages[pathKey] {
                    let existingIDs = Set(existing.items.map(\.id))
                    let appended = page.items.filter { !existingIDs.contains($0.id) }
                    self.childrenPages[pathKey] = UITermPage(items: existing.items + appended, total: page.total)
                } else {
                    self.childrenPages[pathKey] = UITermPage(page)
                }
                self.rebuildFlattenedRows()
            }
        }
    }

    func navigateToRoot(reader: Mdx2Reader) {
        revealTask?.cancel()
        gridTask?.cancel()
        treeGeneration &+= 1
        gridGeneration &+= 1
        breadcrumb.removeAll()
        breadcrumbPathKeys.removeAll()
        selectedTreePathKey = nil
        selectedTreeTerm = nil
        activePathContext = nil
        showingLLTSiblingsParentPT = nil
        highlightedSiblingLLTID = nil
        flashingTreePathKey = nil
        gridOffset = 0
        roots = reader.roots()
        rebuildFlattenedRows()
        let rootPage = UITermPage(items: Array(roots.prefix(pageSize)), total: roots.count)
        gridPage = rootPage
        if let first = roots.first {
            treeScrollRequest = ScrollRequest(targetID: TreeNodeInstanceID.makePathKey(chain: [first]), flash: false)
        }
        prefetchChildCounts(for: rootPage.items, reader: reader)
    }

    /// Selects a specific node instance inside the left tree without jumping branches.
    func selectTreeRow(chain: [MedDRATerm], reader: Mdx2Reader, expandIfNeeded: Bool = false) {
        guard let term = chain.last else { return }
        let key = TreeNodeInstanceID.makePathKey(chain: chain)
        selectedTreePathKey = key
        selectedTreeTerm = term
        breadcrumb = chain
        breadcrumbPathKeys = chain.indices.map { TreeNodeInstanceID.makePathKey(chain: Array(chain[0...$0])) }
        if term.level != .llt {
            showingLLTSiblingsParentPT = nil
            highlightedSiblingLLTID = nil
            loadGridPage(parent: term, offset: 0, reader: reader)
            if expandIfNeeded && !expandedPathKeys.contains(key) {
                toggleExpand(pathKey: key, node: term, reader: reader)
            }
        } else if chain.count >= 2 {
            let parentPT = chain[chain.count - 2]
            loadLLTSiblings(parentPT: parentPT, highlightLLT: term, reader: reader)
        }
        // Keep activePathContext aligned with selected branch when possible
        let expectedSOC = chain.first?.code
        if activePathContext?.soc.code != expectedSOC || activePathContext?.chain(upTo: term.level).last?.id != term.id {
            Task {
                let firstMatching = await Task.detached(priority: .userInitiated) {
                    let page = reader.pathsPage(for: term, offset: 0, limit: 200)
                    return page.items.first { $0.chain(upTo: term.level).map(\.id) == chain.map(\.id) }
                        ?? page.items.first { $0.soc.code == expectedSOC }
                }.value
                await MainActor.run {
                    if self.selectedTreePathKey == key {
                        self.activePathContext = firstMatching
                    }
                }
            }
        }
    }

    /// Core unified reveal algorithm for all 17 click sources: preserves secondary SOC paths,
    /// jumps straight to child offsets beyond 50 via reader.indexOfChild, expands ancestors,
    /// centers scroll with a 0.8s cobalt flash, and populates sibling LLTs at the leaf level.
    func revealInTree(
        term: MedDRATerm,
        preferredPath: HierarchyPath? = nil,
        reader: Mdx2Reader,
        onNotice: ((String) -> Void)? = nil
    ) {
        revealTask?.cancel()
        treeGeneration &+= 1
        let gen = treeGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)

        if !term.current && !includeNonCurrent {
            includeNonCurrent = true
            onNotice?("已自动显示非现行术语以定位 \(term.codeText)")
        }
        let includeNC = includeNonCurrent
        let size = pageSize
        let existingPages = childrenPages

        revealTask = Task {
            let payload = await Task.detached(priority: .userInitiated) { () -> ([MedDRATerm], HierarchyPath?, [String: UITermPage], UITermPage, Int, MedDRATerm?) in
                // Step 1: resolve exact branch (preserving preferredPath including secondary SOC!)
                let resolvedPath: HierarchyPath?
                if let preferredPath, preferredPath.chain(upTo: term.level).last?.id == term.id {
                    resolvedPath = preferredPath
                } else {
                    resolvedPath = reader.pathsPage(for: term, offset: 0, limit: 1).items.first
                }
                let chain: [MedDRATerm]
                if term.level == .soc {
                    chain = [term]
                } else if let resolvedPath {
                    chain = resolvedPath.chain(upTo: term.level)
                } else {
                    chain = [term]
                }

                // Step 2: ensure every ancestor is loaded far enough to include the next child
                var updatedPages = [String: UITermPage]()
                if chain.count >= 2 {
                    for i in 0..<(chain.count - 1) {
                        let parent = chain[i]
                        let child = chain[i + 1]
                        let parentKey = TreeNodeInstanceID.makePathKey(chain: Array(chain[0...i]))
                        var loaded = existingPages[parentKey]?.items ?? []
                        var total = existingPages[parentKey]?.total ?? 0
                        if !loaded.contains(where: { $0.id == child.id }) {
                            let childIdx = reader.indexOfChild(child, under: parent, includeNonCurrent: includeNC) ?? 0
                            let needed = ((childIdx / size) + 1) * size
                            var offset = loaded.count
                            if existingPages[parentKey] == nil {
                                offset = 0
                                loaded = []
                            }
                            var fetched = loaded
                            var seen = Set(fetched.map(\.id))
                            while offset < needed {
                                if Task.isCancelled { break }
                                let step = min(1000, needed - offset)
                                let page = reader.children(of: parent, offset: offset, limit: step, includeNonCurrent: includeNC)
                                total = page.total
                                if page.items.isEmpty { break }
                                for item in page.items where seen.insert(item.id).inserted {
                                    fetched.append(item)
                                }
                                offset += page.items.count
                                if offset >= total { break }
                            }
                            updatedPages[parentKey] = UITermPage(items: fetched, total: total)
                        }
                    }
                }

                // Step 3: populate center pane (sibling LLTs when target is LLT)
                if term.level == .llt, chain.count >= 2 {
                    let parentPT = chain[chain.count - 2]
                    let siblingIdx = reader.indexOfChild(term, under: parentPT, includeNonCurrent: includeNC) ?? 0
                    let pageOffset = (siblingIdx / size) * size
                    let page = reader.children(of: parentPT, offset: pageOffset, limit: size, includeNonCurrent: includeNC)
                    return (chain, resolvedPath, updatedPages, UITermPage(page), pageOffset, parentPT)
                } else {
                    let page = reader.children(of: term, offset: 0, limit: size, includeNonCurrent: includeNC)
                    return (chain, resolvedPath, updatedPages, UITermPage(page), 0, nil)
                }
            }.value

            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.treeGeneration == gen,
                      DictionaryIdentity(reader: reader) == expectedIdentity else { return }
                let (chain, resolvedPath, updatedPages, centerPage, centerOffset, siblingParentPT) = payload
                for (key, page) in updatedPages {
                    self.childrenPages[key] = page
                }
                if chain.count >= 2 {
                    for i in 0..<(chain.count - 1) {
                        let ancestorKey = TreeNodeInstanceID.makePathKey(chain: Array(chain[0...i]))
                        self.expandedPathKeys.insert(ancestorKey)
                        if let page = self.childrenPages[ancestorKey] {
                            self.childCountCache[chain[i].id] = page.total
                        }
                    }
                }
                let targetKey = TreeNodeInstanceID.makePathKey(chain: chain)
                self.selectedTreePathKey = targetKey
                self.selectedTreeTerm = term
                self.activePathContext = resolvedPath
                self.breadcrumb = chain
                self.breadcrumbPathKeys = chain.indices.map { TreeNodeInstanceID.makePathKey(chain: Array(chain[0...$0])) }
                self.rebuildFlattenedRows()
                self.triggerTreeFlash(pathKey: targetKey)
                self.treeScrollRequest = ScrollRequest(targetID: targetKey, flash: true)

                self.showingLLTSiblingsParentPT = siblingParentPT
                self.highlightedSiblingLLTID = siblingParentPT != nil ? term.id : nil
                self.gridOffset = centerOffset
                self.gridPage = centerPage
                self.isLoadingGrid = false
                if siblingParentPT != nil {
                    self.centerScrollRequest = ScrollRequest(targetID: "center:\(term.id)", flash: true)
                } else if let first = centerPage.items.first {
                    self.centerScrollRequest = ScrollRequest(targetID: "center:\(first.id)", flash: false)
                    self.prefetchChildCounts(for: centerPage.items, reader: reader)
                }
            }
        }
    }

    private func triggerTreeFlash(pathKey: String) {
        flashClearTask?.cancel()
        flashingTreePathKey = pathKey
        flashClearTask = Task {
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self.flashingTreePathKey == pathKey {
                    self.flashingTreePathKey = nil
                }
            }
        }
    }

    private func triggerSMQFlash(code: UInt32) {
        smqFlashClearTask?.cancel()
        flashingSMQCode = code
        smqFlashClearTask = Task {
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if self.flashingSMQCode == code {
                    self.flashingSMQCode = nil
                }
            }
        }
    }

    func loadGridPage(parent: MedDRATerm, offset: Int, reader: Mdx2Reader, preservingSiblingContext: Bool = false) {
        gridTask?.cancel()
        gridGeneration &+= 1
        let gen = gridGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let includeNC = includeNonCurrent
        let size = pageSize
        isLoadingGrid = true
        gridTask = Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.children(of: parent, offset: offset, limit: size, includeNonCurrent: includeNC)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.gridGeneration == gen,
                      DictionaryIdentity(reader: reader) == expectedIdentity else { return }
                self.isLoadingGrid = false
                if !preservingSiblingContext {
                    self.showingLLTSiblingsParentPT = nil
                    self.highlightedSiblingLLTID = nil
                }
                self.gridOffset = offset
                self.gridPage = UITermPage(page)
                self.childCountCache[parent.id] = page.total
                if preservingSiblingContext,
                   let hlID = self.highlightedSiblingLLTID,
                   page.items.contains(where: { $0.id == hlID }) {
                    self.centerScrollRequest = ScrollRequest(targetID: "center:\(hlID)", flash: false)
                } else if let first = page.items.first {
                    self.centerScrollRequest = ScrollRequest(targetID: "center:\(first.id)", flash: false)
                }
                self.prefetchChildCounts(for: page.items, reader: reader)
            }
        }
    }

    func loadLLTSiblings(parentPT: MedDRATerm, highlightLLT: MedDRATerm, reader: Mdx2Reader) {
        gridTask?.cancel()
        gridGeneration &+= 1
        let gen = gridGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let includeNC = includeNonCurrent
        let size = pageSize
        isLoadingGrid = true
        gridTask = Task {
            let payload = await Task.detached(priority: .userInitiated) { () -> (TermPage, Int) in
                let idx = reader.indexOfChild(highlightLLT, under: parentPT, includeNonCurrent: includeNC) ?? 0
                let offset = (idx / size) * size
                return (reader.children(of: parentPT, offset: offset, limit: size, includeNonCurrent: includeNC), offset)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.gridGeneration == gen,
                      DictionaryIdentity(reader: reader) == expectedIdentity else { return }
                self.isLoadingGrid = false
                self.showingLLTSiblingsParentPT = parentPT
                self.highlightedSiblingLLTID = highlightLLT.id
                self.gridOffset = payload.1
                self.gridPage = UITermPage(payload.0)
                self.centerScrollRequest = ScrollRequest(targetID: "center:\(highlightLLT.id)", flash: true)
            }
        }
    }

    private func prefetchChildCounts(for items: [MedDRATerm], reader: Mdx2Reader) {
        let missing = items.filter { $0.level != .llt && childCountCache[$0.id] == nil }
        guard !missing.isEmpty else { return }
        let includeNC = includeNonCurrent
        let expectedIdentity = DictionaryIdentity(reader: reader)
        countTask?.cancel()
        countTask = Task {
            let counts = await Task.detached(priority: .utility) { () -> [String: Int] in
                var map = [String: Int]()
                for item in missing {
                    if Task.isCancelled { break }
                    map[item.id] = reader.children(of: item, offset: 0, limit: 0, includeNonCurrent: includeNC).total
                }
                return map
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard DictionaryIdentity(reader: reader) == expectedIdentity else { return }
                for (id, total) in counts {
                    self.childCountCache[id] = total
                }
            }
        }
    }

    func refreshAfterNonCurrentToggle(reader: Mdx2Reader) {
        childCountCache.removeAll()
        childrenPages.removeAll()
        let activeRows = flattenedRows.filter {
            if case .node(_, _, let expanded, _, _, _) = $0.kind { return expanded }
            return false
        }
        for row in activeRows {
            if let term = row.term {
                loadChildren(pathKey: row.id, of: term, offset: 0, reader: reader)
            }
        }
        if let siblingParent = showingLLTSiblingsParentPT, let llt = selectedTreeTerm, llt.level == .llt {
            loadLLTSiblings(parentPT: siblingParent, highlightLLT: llt, reader: reader)
        } else if let parent = breadcrumb.last {
            loadGridPage(parent: parent, offset: 0, reader: reader)
        } else {
            let rootPage = UITermPage(items: Array(roots.prefix(pageSize)), total: roots.count)
            gridPage = rootPage
            prefetchChildCounts(for: rootPage.items, reader: reader)
        }
        reloadSMQList(reader: reader)
        if let smq = selectedSMQ {
            loadSMQMembers(code: smq.code, offset: 0, reader: reader)
        }
    }

    func reloadSMQList(
        reader: Mdx2Reader,
        preserveSelection: Bool = true,
        onSelectionChanged: ((SMQ?) -> Void)? = nil
    ) {
        smqTask?.cancel()
        smqListGeneration &+= 1
        let gen = smqListGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let query = smqQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let includeNC = includeNonCurrent
        isLoadingSMQ = true
        smqTask = Task {
            let hits = await Task.detached(priority: .userInitiated) {
                reader.searchSMQRanked(query, includeNonCurrent: includeNC)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.smqListGeneration == gen,
                      DictionaryIdentity(reader: reader) == expectedIdentity else { return }
                self.isLoadingSMQ = false
                self.smqHits = hits
                if hits.isEmpty {
                    self.selectedSMQ = nil
                    self.selectedSMQMemberKey = nil
                    self.smqMembersPage = nil
                    self.smqMembersOffset = 0
                    self.isLoadingSMQMembers = false
                    onSelectionChanged?(nil)
                } else if preserveSelection, let current = self.selectedSMQ,
                          let updated = hits.first(where: { $0.smq.code == current.code })?.smq {
                    self.selectedSMQ = updated
                    onSelectionChanged?(updated)
                } else if let first = hits.first?.smq {
                    self.selectedSMQ = first
                    self.selectedSMQMemberKey = nil
                    self.smqMembersOffset = 0
                    self.loadSMQMembers(code: first.code, offset: 0, reader: reader)
                    onSelectionChanged?(first)
                }
            }
        }
    }

    func selectSMQ(_ smq: SMQ, reader: Mdx2Reader, scroll: Bool = false) {
        selectedSMQ = smq
        selectedSMQMemberKey = nil
        smqMembersOffset = 0
        if scroll {
            smqScrollRequest = ScrollRequest(targetID: "smq:\(smq.code)", flash: true)
            triggerSMQFlash(code: smq.code)
        }
        loadSMQMembers(code: smq.code, offset: 0, reader: reader)
    }

    func revealSMQ(
        code: UInt32,
        reader: Mdx2Reader,
        originTerm: MedDRATerm? = nil,
        onNotice: ((String) -> Void)? = nil
    ) {
        subMode = .smq
        if let originTerm {
            smqOriginTerm = originTerm
        }
        smqTask?.cancel()
        smqListGeneration &+= 1
        let gen = smqListGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let currentQuery = smqQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentIncludeNC = includeNonCurrent

        isLoadingSMQ = true
        smqTask = Task {
            let outcome = await Task.detached(priority: .userInitiated) { () -> (SMQ?, [SMQSearchHit], Bool, Bool) in
                var includeNC = currentIncludeNC
                var target = reader.smq(code: code, includeNonCurrent: includeNC)
                var enabledNC = false
                if target == nil {
                    target = reader.smq(code: code, includeNonCurrent: true)
                    if target != nil {
                        includeNC = true
                        enabledNC = true
                    }
                }
                var hits = reader.searchSMQRanked(currentQuery, includeNonCurrent: includeNC)
                var clearedFilter = false
                if !currentQuery.isEmpty && !hits.contains(where: { $0.smq.code == code }) {
                    hits = reader.searchSMQRanked("", includeNonCurrent: includeNC)
                    clearedFilter = true
                }
                return (target, hits, clearedFilter, enabledNC)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.smqListGeneration == gen,
                      DictionaryIdentity(reader: reader) == expectedIdentity else { return }
                self.isLoadingSMQ = false
                let (target, hits, clearedFilter, enabledNC) = outcome
                if enabledNC {
                    self.includeNonCurrent = true
                }
                if clearedFilter {
                    self.smqQuery = ""
                }
                self.smqHits = hits
                if let target {
                    self.selectedSMQ = target
                    self.selectedSMQMemberKey = nil
                    self.smqScopeFilter = nil
                    self.smqCategoryFilter = nil
                    self.smqMembersOffset = 0
                    self.smqScrollRequest = ScrollRequest(targetID: "smq:\(target.code)", flash: true)
                    self.triggerSMQFlash(code: target.code)
                    self.loadSMQMembers(code: target.code, offset: 0, reader: reader)
                }
                if clearedFilter && enabledNC {
                    onNotice?("已重置 SMQ 筛选并显示非活动 SMQ 以定位 \(code)")
                } else if clearedFilter {
                    onNotice?("已重置 SMQ 筛选以定位 SMQ \(code)")
                } else if enabledNC {
                    onNotice?("已自动显示非活动 SMQ 以定位 SMQ \(code)")
                }
            }
        }
    }

    func loadSMQMembers(code: UInt32, offset: Int, reader: Mdx2Reader) {
        smqMembersTask?.cancel()
        smqMembersGeneration &+= 1
        let gen = smqMembersGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let scope = smqScopeFilter
        let category = smqCategoryFilter
        let includeNC = includeNonCurrent
        let size = pageSize
        isLoadingSMQMembers = true
        smqMembersTask = Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.smqMembers(code: code, offset: offset, limit: size, scope: scope, category: category, includeNonCurrent: includeNC)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.smqMembersGeneration == gen,
                      DictionaryIdentity(reader: reader) == expectedIdentity else { return }
                self.isLoadingSMQMembers = false
                self.smqMembersOffset = offset
                self.smqMembersPage = page
            }
        }
    }
}

// MARK: - Batch Coding Workspace State (Sprint V2-1 streaming, paging & atomic bundle APIs)
@MainActor
@Observable
final class CodingState {
    enum ColumnMapperMode: Equatable {
        case newImport
        case reconfigureCurrentFile
        case auditImport
    }

    var document: ListingDocument?
    var pendingDocumentURL: URL?
    var lastListingURL: URL?
    var mapperMode: ColumnMapperMode = .newImport
    var session: CodingSession? {
        didSet {
            guard session !== oldValue else { return }
            tableRefresh?.cancel()
            sheetTables = []; uniqueRows = []; selectedSheetName = nil; aiBatchProgress = nil
            targetColumns = [:]; tableRevision &+= 1; revisionToken = nil; effectiveRows = []; tableFilters = [:]; tableSort = [:]
            showUniqueTerms = false; expandCodingColumns = false
            resetV24ViewState()
            cancelPendingWrites()
            rowSummaries = []
            allRowModels = []
            modelIndices = [:]
            selectedRowIDs.removeAll()
            invalidateFocus()
            rebuildPage()
        }
    }
    var showUniqueTerms = false { didSet { if oldValue != showUniqueTerms { tableContextChanged() } } }
    var expandCodingColumns = false
    var selectedSheetName: String? { didSet {
        if oldValue != selectedSheetName { tableContextChanged() }
    } }
    var targetColumns = [String:Int]() { didSet {
        if oldValue != targetColumns { tableContextChanged() }
    } }
    private(set) var revisionToken: CodingRevision?
    private(set) var effectiveRows = [EffectiveOccurrence]()
    var tableFilters = [String:[ColumnFilterSpec]]() { didSet { checkFocus() } }
    var tableSort = [String:SheetSort]()
    var aiBatchProgress: AIBatchProgress?
    private(set) var sheetTables = [SheetTableModel]()
    private(set) var uniqueRows = [CodingRowSummary]()
    private(set) var tableRevision: UInt64 = 0
    // v2.4 UI state (per-session, zero persistence of patient data)
    var triageFilter: CodingTriageFilter = .all { didSet { checkFocus() } }
    var uniqueSheetScope: String? = nil { didSet { if oldValue != uniqueSheetScope { tableContextChanged() } } }
    var freezeCodingColumns: Bool = true
    var compactRowDensity: Bool = false
    var frozenPaneWidth: CGFloat = 400
    /// A nil width means that all columns must share the horizontally scrollable table.
    static func frozenWidth(container: CGFloat, requested: CGFloat, content: CGFloat) -> CGFloat? {
        let available = container - 220
        guard container >= 640, available >= content else { return nil }
        return min(available, max(300, content, requested))
    }
    var hiddenColumnsBySheet = [String: Set<Int>]()
    var columnWidthsBySheet = [String: [String: CGFloat]]()
    var scrollOriginBySheet = [String: CGPoint]()
    var selectedOriginalRowBySheet = [String: Int]() {
        didSet { if oldValue != selectedOriginalRowBySheet { cancelDetail() } }
    }
    var selectedOriginalRowsBySheet = [String: Set<Int>]()
    var rowScrollRequest: (sheetName: String, originalRowNumber: Int, nonce: UUID)? = nil
    var rowPulseRequest: (sheetName: String, originalRowNumber: Int, severity: SeverityLevel, nonce: UUID)? = nil
    var workbenchMode: WorkbenchMode = .coding { didSet { if oldValue != workbenchMode { reviewFiltersChanged() } } }
    var reviewFilter: ReviewTriageFilter = .all { didSet { reviewFiltersChanged() } }
    var reviewSeveritySubFilter: ReviewSeveritySubFilter = .all { didSet { reviewFiltersChanged() } }
    var showConsistencyDrawer: Bool = false
    var consistencyFilterGroup: (title: String, keys: Set<OccurrenceKey>)? = nil { didSet { reviewFiltersChanged() } }
    var lastBackfilledRowNumbersBySheet: [String: Set<Int>] = [:]
    var lastBackfilledNonce: UUID = UUID()
    var lastAIBatchFailedIDs: [String] = []
    var lastAIBatchAttentionIDs: [String] = []
    var lastAIBatchSkippedIDs: [String] = []
    var lastBatchSkippedBlankInfo: (sheetName: String, count: Int, firstRowNumber: Int)? = nil
    enum DiagnosticActionKind {
        case switchDictionary(version: String, signature: String?)
        case bindOriginal
        case locateFirstAttention
    }
    var diagnosticAction: (title: String, kind: DiagnosticActionKind)? = nil
    struct Drilldown {
        let termID: String, sheet: String?, uniqueSheet: String?, targets: [String:Int]
        let filters: [String:[ColumnFilterSpec]], sorts: [String:SheetSort], triage: CodingTriageFilter
        let search: String, scroll: [String:CGPoint], sortColumn: CodingSortColumn, ascending: Bool
        let matches: [OccurrenceKey]
    }
    private(set) var drilldownReturnState: Drilldown?
    private(set) var drillTermID: String?
    var drillPositions: [OccurrenceKey] { drilldownReturnState?.matches ?? [] }
    var pendingFilterPopoverColumnKey: String? = nil
    var aiEligibleUniqueCount: Int = 0
    var aiBatchStartedAt: Date? = nil
    var lastAIBatchElapsedSeconds: Double? = nil
    var showClinicalExcelExportSheet: Bool = false
    var clinicalExcelExportReceipt: ExcelExportReceipt? = nil
    private(set) var canUndoRowOverride: Bool = false
    private(set) var exceptionCountByTermID = [String: Int]()
    private(set) var exceptionCountBySheetTerm = [String: [String: Int]]()
    private(set) var occurrenceCountBySheetTerm = [String: [String: Int]]()
    private(set) var sheetUniqueRows = [String: [CodingRowSummary]]()
    var hasOriginalWorkbookForExcel: Bool { !sheetTables.isEmpty }
    var totalOriginalRowCount: Int { sheetTables.reduce(0) { $0 + $1.rows.count } }

    @ObservationIgnored private var tableRefresh:Task<Void,Never>?
    var selectedTable: SheetTableModel? {
        guard let table = sheetTables.first(where: { $0.sheetName == selectedSheetName }) else { return nil }
        let column = targetColumns[table.sheetName] ?? columnOverrides.first { $0.sheetName == table.sheetName }?.columnIndex
        return column == nil || column == table.targetColumnIndex ? table : nil
    }
    var targetColumnIndex: Int? { selectedTable?.targetColumnIndex }
    var rowMode: Bool { !showUniqueTerms && !sheetTables.isEmpty }
    private func tableContextChanged() {
        cancelPendingWrites()
        tableRevision &+= 1
        codingTypeFilter = nil
        selectedRowIDs.removeAll()
        selectedOriginalRowBySheet.removeAll()
        selectedOriginalRowsBySheet.removeAll()
        invalidateFocus()
    }
    private var filtersReviewPositions: Bool {
        rowMode && workbenchMode == .review && (reviewFilter != .all || consistencyFilterGroup != nil)
    }

    private func reviewFiltersChanged() {
        tableRevision &+= 1
        checkFocus()
        guard rowMode, let table = selectedTable else { return }
        let name = table.sheetName
        let numbers = Set(visibleIndices().map { table.rows[$0].originalRowNumber })
        if let n = selectedOriginalRowBySheet[name], !numbers.contains(n) { selectedOriginalRowBySheet[name] = nil }
        selectedOriginalRowsBySheet[name]?.formIntersection(numbers)
    }

    // Capture immutable filter values so the table can run the same query off the main thread.
    func rowQuery() -> @Sendable (SheetTableModel) -> [Int] {
        let mode = workbenchMode, triage = triageFilter, filter = reviewFilter
        let severity = reviewSeveritySubFilter, keys = consistencyFilterGroup?.keys
        let search = tableSearch, drill = drillTermID, name = selectedSheetName ?? ""
        let filters = filters(for:name), sort = sort(for:name)
        return { table in
            guard table.sheetName == name else { return [] }
            let indices = table.rowIndices(filters:filters,sort:sort,buckets:mode == .coding ? triage.buckets : [],
                                           search:search,termID:drill)
            return indices.filter { i in
                let row = table.rows[i]
                #if INTERNAL_DGX
                if mode == .coding { return triage != .fastPass || row.coding?.source == "快速匹配" }
                #else
                if mode == .coding { return true }
                #endif
                if let keys {
                    let key = OccurrenceKey(sheet:name,column:row.submitted?.id.column ?? table.targetColumnIndex ?? -1,
                                            row:row.originalRowNumber)
                    guard keys.contains(key) else { return false }
                }
                switch filter {
                case .all: return true
                case .consistent: return row.reviewStatus == .consistent
                case .query: return row.reviewStatus == .query
                case .resolved: return row.reviewStatus == .resolved
                case .needsReview:
                    guard row.reviewStatus == .needsReview else { return false }
                    switch severity {
                    case .all: return true
                    case .critical: return row.reviewRisk == .p0
                    case .major: return row.reviewRisk == .p1
                    case .minor: return row.reviewRisk == .p2
                    case .candidateDifference: return row.candidateDifference != nil
                    }
                }
            }
        }
    }
    func visibleIndices() -> [Int] {
        guard let table = selectedTable else { return [] }
        return rowQuery()(table)
    }
    func focusedKey(for id:String) -> OccurrenceKey? {
        guard rowMode, let sheet = selectedTable, let col = sheet.targetColumnIndex,
              let number = selectedOriginalRowBySheet[sheet.sheetName],
              visibleIndices().contains(where: {
                  let row = sheet.rows[$0]
                  return row.originalRowNumber == number && row.termIDs[col] == id && row.coding?.id == id
              }) else { return nil }
        return OccurrenceKey(sheet:sheet.sheetName,column:col,row:number)
    }
    func displayedRow(_ id:String) -> CodingRowSummary? {
        if !rowMode { return filteredUniqueRows().first { $0.id == id } }
        guard let table = selectedTable else { return nil }
        if let key = focusedKey(for:id) { return table.rows.first { $0.originalRowNumber == key.row }?.coding }
        let visible = visibleIndices().compactMap { table.rows[$0].coding }.filter { $0.id == id }
        guard let first = visible.first, visible.allSatisfy({ $0.llt == first.llt && $0.status == first.status }) else { return nil }
        return first
    }
    private func checkFocus(cancelWrites: Bool = true) {
        if cancelWrites { cancelPendingWrites() }
        guard let id = selectedTermID else { return }
        if !isVisible(id) || (rowMode && selectedSheetName.flatMap { selectedOriginalRowBySheet[$0] } != nil && focusedKey(for:id) == nil) {
            if let name = selectedSheetName { selectedOriginalRowBySheet[name] = nil }
            invalidateFocus()
        }
    }
    var triageCounts: [CodingTriageBucket:Int] {
        triageCountsForCurrentScope()
    }
    func triageCountsForCurrentScope() -> [CodingTriageBucket: Int] {
        let rows: [CodingRowSummary]
        if showUniqueTerms {
            if let sheet = uniqueSheetScope, let scoped = sheetUniqueRows[sheet] {
                rows = scoped
            } else {
                rows = uniqueRows
            }
        } else {
            rows = selectedTable?.rows.compactMap(\.coding) ?? []
        }
        return Dictionary(grouping: rows, by: \.triage).mapValues(\.count)
    }
    var uniqueScopeSheets:Set<String> {
        if showUniqueTerms, let name = uniqueSheetScope { return [name] }
        return Set(effectiveRows.map { $0.occurrence.sheet })
    }
    func activeUniqueRows() -> [CodingRowSummary] {
        if let sheet = uniqueSheetScope { return sheetUniqueRows[sheet] ?? [] }
        return uniqueRows
    }
    func filteredUniqueRows() -> [CodingRowSummary] {
        let base = activeUniqueRows()
        let q = tableSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let buckets = triageFilter.buckets
        let filtered = base.filter { row in
            #if INTERNAL_DGX
            if triageFilter == .fastPass && row.source != "快速匹配" { return false }
            #endif
            if !buckets.isEmpty && !buckets.contains(row.triage) { return false }
            if !q.isEmpty {
                let hitRaw = row.rawTerm.localizedCaseInsensitiveContains(q)
                let hitDomain = row.domain.rawValue.localizedCaseInsensitiveContains(q)
                let hitCode = [row.llt?.code, row.pt?.code, row.soc?.code].compactMap { $0 }.contains { String($0).contains(q) }
                let hitName = [row.llt, row.pt, row.soc].compactMap { $0 }.contains {
                    $0.primary.localizedCaseInsensitiveContains(q) || $0.secondary.localizedCaseInsensitiveContains(q)
                }
                let hitSource = row.source.localizedCaseInsensitiveContains(q)
                if !(hitRaw || hitDomain || hitCode || hitName || hitSource) { return false }
            }
            return true
        }
        return sortedRows(filtered)
    }
    func filters(for sheetName: String) -> [ColumnFilterSpec] {
        tableFilters[sheetName] ?? []
    }
    func setFilter(_ spec: ColumnFilterSpec?, forColumn columnKey: String, in sheetName: String) {
        var list = (tableFilters[sheetName] ?? []).filter { $0.columnKey != columnKey }
        if let spec {
            let hasValues = !spec.selectedValues.isEmpty
            let hasText = !(spec.containsText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if hasValues || hasText {
                list.append(spec)
            }
        }
        tableFilters[sheetName] = list.isEmpty ? nil : list
    }
    func clearAllColumnFilters(in sheetName: String) {
        tableFilters[sheetName] = nil
        tableSort[sheetName] = nil
        drillTermID = nil
        tableRevision &+= 1
    }
    func sort(for sheetName: String) -> SheetSort {
        tableSort[sheetName] ?? .original
    }
    func setSort(_ sort: SheetSort, in sheetName: String) {
        if case .original = sort {
            tableSort[sheetName] = nil
        } else {
            tableSort[sheetName] = sort
        }
    }
    func cycleSort(columnKey: String, in sheetName: String) {
        let current = sort(for: sheetName)
        switch current {
        case .ascending(let k) where k == columnKey:
            setSort(.descending(columnKey), in: sheetName)
        case .descending(let k) where k == columnKey:
            setSort(.original, in: sheetName)
        default:
            setSort(.ascending(columnKey), in: sheetName)
        }
    }
    func drillDownToRowView(termID: String, rawTerm: String, preferredSheet: String? = nil) {
        let positions = effectiveRows.filter {
            $0.row.id == termID && (uniqueSheetScope == nil || $0.occurrence.sheet == uniqueSheetScope)
        }.map { OccurrenceKey($0.occurrence) }
        guard let first = positions.first(where: { $0.sheet == preferredSheet }) ?? positions.first else { return }
        drilldownReturnState = Drilldown(termID:termID,sheet:selectedSheetName,uniqueSheet:uniqueSheetScope,
            targets:targetColumns,filters:tableFilters,sorts:tableSort,triage:triageFilter,search:tableSearch,
            scroll:scrollOriginBySheet,sortColumn:sortColumn,ascending:sortAscending,matches:positions)
        for key in positions {
            tableFilters[key.sheet] = nil
            tableSort[key.sheet] = nil
        }
        var columns = targetColumns
        for key in positions.reversed() { columns[key.sheet] = key.column }
        if positions.contains(where: { key in sheetTables.first(where: { $0.sheetName == key.sheet })?.targetColumnIndex != key.column }) {
            targetColumns = columns
            scheduleTableRefresh()
        }
        selectedSheetName = first.sheet
        showUniqueTerms = false
        triageFilter = .all
        tableSearch = ""
        drillTermID = termID
        tableRevision &+= 1
    }
    func returnToUniqueViewFromDrilldown() {
        guard let dd = drilldownReturnState else { return }
        drilldownReturnState = nil
        drillTermID = nil
        let changed = targetColumns != dd.targets
        targetColumns = dd.targets
        selectedSheetName = dd.sheet
        uniqueSheetScope = dd.uniqueSheet
        tableFilters = dd.filters
        tableSort = dd.sorts
        triageFilter = dd.triage
        tableSearch = dd.search
        scrollOriginBySheet = dd.scroll
        sortColumn = dd.sortColumn
        sortAscending = dd.ascending
        showUniqueTerms = true
        selectedTermID = dd.termID
        pendingScrollRowID = dd.termID
        if changed { scheduleTableRefresh() }
    }
    func locateTermInUniqueView(termID: String) {
        drilldownReturnState = nil
        drillTermID = nil
        uniqueSheetScope = selectedSheetName
        showUniqueTerms = true
        triageFilter = .all
        selectedTermID = termID
        pendingScrollRowID = termID
    }
    func makeRowScopeContext(termID: String, sheetName: String, originalRowNumber: Int, isCurrentRowException: Bool) -> RecodeRowScopeContext {
        let count = occurrenceCountBySheetTerm[sheetName]?[termID]
            ?? selectedTable?.rows.filter { $0.coding?.id == termID }.count
            ?? 1
        let excCount = exceptionCountBySheetTerm[sheetName]?[termID] ?? 0
        return RecodeRowScopeContext(
            sheetName: sheetName,
            originalRowNumber: originalRowNumber,
            matchingCountInSheet: max(1, count),
            existingExceptionCount: excCount,
            isCurrentRowException: isCurrentRowException,
            affectedSheetsSummary: nil, expected: revisionToken, sheets: [sheetName], column: targetColumnIndex
        )
    }
    func makeUniqueScopeContext(termID: String) -> RecodeRowScopeContext? {
        var parts = [String]()
        var totalRows = 0
        var totalExc = 0
        for sheet in sheetTables where uniqueSheetScope == nil || uniqueSheetScope == sheet.sheetName {
            let cnt = occurrenceCountBySheetTerm[sheet.sheetName]?[termID] ?? 0
            if cnt > 0 {
                parts.append("\(sheet.sheetName)（\(cnt) 行）")
                totalRows += cnt
                totalExc += exceptionCountBySheetTerm[sheet.sheetName]?[termID] ?? 0
            }
        }
        guard !parts.isEmpty else { return nil }
        let firstSheet = sheetTables.first { (occurrenceCountBySheetTerm[$0.sheetName]?[termID] ?? 0) > 0 }?.sheetName ?? ""
        let excNote = totalExc > 0 ? "，含 \(totalExc) 条单行特例" : ""
        let summary = "涉及 \(parts.joined(separator: "、"))，共 \(totalRows) 行\(excNote)"
        return RecodeRowScopeContext(
            sheetName: firstSheet,
            originalRowNumber: 0,
            matchingCountInSheet: totalRows,
            existingExceptionCount: totalExc,
            isCurrentRowException: false,
            affectedSheetsSummary: summary, expected: revisionToken, sheets: uniqueScopeSheets
        )
    }
    private func resetV24ViewState() {
        triageFilter = .all
        uniqueSheetScope = nil
        hiddenColumnsBySheet = [:]
        columnWidthsBySheet = [:]
        scrollOriginBySheet = [:]
        selectedOriginalRowBySheet = [:]
        selectedOriginalRowsBySheet = [:]
        rowScrollRequest = nil
        rowPulseRequest = nil
        reviewFilter = .all
        reviewSeveritySubFilter = .all
        showConsistencyDrawer = false
        consistencyFilterGroup = nil
        lastBackfilledRowNumbersBySheet = [:]
        lastAIBatchFailedIDs = []
        lastAIBatchAttentionIDs = []
        lastAIBatchSkippedIDs = []
        lastBatchSkippedBlankInfo = nil
        diagnosticAction = nil
        drilldownReturnState = nil
        drillTermID = nil
        pendingFilterPopoverColumnKey = nil
        aiEligibleUniqueCount = 0
        aiBatchStartedAt = nil
        lastAIBatchElapsedSeconds = nil
        showClinicalExcelExportSheet = false
        clinicalExcelExportReceipt = nil
        canUndoRowOverride = false
        exceptionCountByTermID = [:]
        exceptionCountBySheetTerm = [:]
        occurrenceCountBySheetTerm = [:]
        sheetUniqueRows = [:]
    }
    func refreshTables() async {
        guard let session else { return }
        let targets = targetColumns
        let snapshot = await session.tableSnapshot(targetColumns: targets)
        guard !Task.isCancelled, self.session === session, targets == targetColumns,
              snapshot.revision >= (revisionToken?.revision ?? 0) else { return }
        tableRevision &+= 1
        revisionToken = snapshot.token
        sheetTables = snapshot.tables
        uniqueRows = snapshot.unique
        sheetUniqueRows = snapshot.bySheet
        canUndoRowOverride = snapshot.canUndo
        aiEligibleUniqueCount = snapshot.eligible
        let effective = snapshot.effective
        effectiveRows = effective

        var excByTerm = [String: Int]()
        var excBySheetTerm = [String: [String: Int]]()
        var occBySheetTerm = [String: [String: Int]]()
        for item in effective {
            let termID = item.row.id
            let sheet = item.occurrence.sheet
            occBySheetTerm[sheet, default: [:]][termID, default: 0] += 1
            if item.isException {
                excByTerm[termID, default: 0] += 1
                excBySheetTerm[sheet, default: [:]][termID, default: 0] += 1
            }
        }
        exceptionCountByTermID = excByTerm
        exceptionCountBySheetTerm = excBySheetTerm
        occurrenceCountBySheetTerm = occBySheetTerm

        if !sheetTables.contains(where:{ $0.sheetName == selectedSheetName }) { selectedSheetName = sheetTables.first?.sheetName }
        if sheetTables.isEmpty { showUniqueTerms = true }
        checkFocus(cancelWrites:false)
    }
    func scheduleTableRefresh() {
        tableRefresh?.cancel()
        tableRefresh = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.refreshTables()
        }
    }
    func applyBatch(_ deltas:[CodingRowDelta],_ progress:AIBatchProgress,reader:Mdx2Reader) {
        aiBatchProgress = progress
        suggestionProgress = .init(completed:progress.completedUnique,total:progress.totalUnique)
        var backfilledTermIDs = Set<String>()
        for delta in deltas {
            backfilledTermIDs.insert(delta.row.id)
            apply(delta,reader:reader,refresh:false)
        }
        if !backfilledTermIDs.isEmpty {
            var map = [String: Set<Int>]()
            for eff in effectiveRows where backfilledTermIDs.contains(eff.row.id) {
                map[eff.occurrence.sheet, default: []].insert(eff.occurrence.row)
            }
            lastBackfilledRowNumbersBySheet = map
            lastBackfilledNonce = UUID()
        }
        if !deltas.isEmpty { scheduleTableRefresh() }
    }
    private(set) var rowSummaries = [CodingRowSummary]()
    private(set) var lastDelta: CodingRowDelta?
    var summary: CodingSummary?
    var domainStats: [CodingStatus: Int] = [:]
    var diffSummary: CodingDiffSummary?
    var diffs: [String:CodingDiff] = [:]
    var diffDisplayInfos: [String: CodingDiffDisplayInfo] = [:]
    var baselineMatchMode: DiffMatchMode? = nil
    var diffFilter: DiffFilter = .all { didSet { if oldValue != diffFilter { filtersChanged() } } }
    var isComparingBaseline: Bool = false
    var isApplyingInherited: Bool = false
    var baselineDismissed: Bool = false
    var inheritedDecisionCount: Int = 0
    var hasSubjectIDValues: Bool = false
    enum InheritConfirmScope: Equatable {
        case allEligible
        case selected(termIDs: [String])
    }

    var showTermMatchInheritSheet: Bool = false
    var inheritConfirmScope: InheritConfirmScope = .allEligible
    var sourceFilename: String = ""
    var boundDictionary: DictionaryIdentity?
    var sessionStatus: CodingSessionStatus = .ready
    var columnOverrides: [ColumnOverride] = []
    var selectedMetaColumns: [ColumnReference] = []

    var codingDirty = false
    @ObservationIgnored var otherUnsavedEdits: (() -> Bool)?
    // WindowBridge reads this synchronously before close and termination.
    var hasUnsavedHumanEdits: Bool {
        get { codingDirty || session?.unsaved.value == true || otherUnsavedEdits?() == true }
        set { codingDirty = newValue }
    }
    var humanEditRevision: UInt64 = 0

    var isImporting: Bool = false
    var isPreparingSelection: Bool = false
    var isSuggesting: Bool = false
    var isLoadingPage: Bool = false
    var suggestionProgress: UISuggestionProgress?

    // Paging & multi-dimensional filtering
    // Legacy WindowBridge input. The table and all actions read only statusGroupFilter.
    var statusFilter: CodingStatusFilter = .all {
        didSet {
            switch statusFilter {
            case .all: statusGroupFilter = .all
            case .pending, .warningsOrCompound: statusGroupFilter = .attention
            case .accepted, .modified: statusGroupFilter = .adjusted
            case .rejected, .querySplit: statusGroupFilter = .queryOrIgnored
            }
        }
    }
    var statusGroupFilter: CodingStatusGroupFilter = .all { didSet { if oldValue != statusGroupFilter { filtersChanged() } } }
    var codingTypeFilter: CodingType? = nil { didSet { if oldValue != codingTypeFilter { filtersChanged() } } }
    var riskFilter: CodingRiskFilter = .all { didSet { if oldValue != riskFilter { filtersChanged() } } }
    var socFilter: UInt32? = nil { didSet { if oldValue != socFilter { filtersChanged() } } }
    var tableSearch: String = "" { didSet { if oldValue != tableSearch { filtersChanged(); checkFocus() } } }
    var sortColumn: CodingSortColumn = .source
    var sortAscending: Bool = true
    var currentPage: Int = 0
    var pageSize: Int = 50
    var totalFilteredRows: Int = 0
    var pagedRows: [CodingRowDisplayModel] = []
    var availableSOCCodes: [UInt32] = []
    var domainScrollRowIDs: [CodingType?: String] = [:]
    var pendingScrollRowID: String? = nil
    var activeRowDetail: CodingRowDetail? = nil
    var isLoadingRowDetail: Bool = false
    var rowDetailGeneration: UInt64 = 0
    var tableStructureToken: UInt64 = 0

    // Multi-selection & inline expansion
    var selectedTermID: String? {
        didSet {
            guard oldValue != selectedTermID else { return }
            cancelDetail()
            inspectorOwnerTermID = nil
            inspectorIsExplicitCandidate = false
            onContextChanged?()
        }
    }
    var selectedRowIDs: Set<String> = []
    var lastClickedRowID: String?
    var expandedOccurrenceIDs: Set<String> = []
    var occurrencesPages: [String: UIOccurrencePage] = [:]
    var loadingOccurrenceIDs: Set<String> = []
    var scrollRequest: ScrollRequest?

    // Embedded inspector & sheets
    var showEmbeddedInspector: Bool = false
    var inspectorOwnerTermID: String? = nil
    var inspectorIsExplicitCandidate: Bool = false
    var showColumnMapper: Bool = false
    var recodeTarget: RecodeTarget?
    var showBatchAcceptSheet: Bool = false
    var showBatchNoteSheet: Bool = false
    var showExportSummarySheet: Bool = false
    var draftMismatch: DraftMismatchContext?
    var lastBatchResult: BatchAcceptanceResult?
    var diagnosticBanner: (title: String, detail: String, severity: SeverityLevel)?
    var columnWidths: CodingColumnWidths = CodingColumnWidths()

    @ObservationIgnored var onContextChanged: (@MainActor () -> Void)?
    @ObservationIgnored var supplementTask:Task<AIBatchResult,Error>?
    @ObservationIgnored var suggestTask: Task<Void, Never>?
    @ObservationIgnored var detailTask: Task<CodingRowDetail, Error>?
    @ObservationIgnored private var modelIndices = [String: Int]()
    @ObservationIgnored var activeImportTask: Task<Void, Never>?
    @ObservationIgnored var baselineTask: Task<Void, Never>?
    @ObservationIgnored var baselineClearTask: Task<Void, Never>?
    @ObservationIgnored var baselineGeneration: UInt64 = 0
    @ObservationIgnored var importGeneration: UInt64 = 0
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var suggestionMap: [String: SearchResponse] = [:]
    @ObservationIgnored private var allRowModels: [CodingRowDisplayModel] = []

    var hasActiveSession: Bool { session != nil && summary != nil }
    var isBaselineBusy: Bool { isComparingBaseline || isApplyingInherited }

    var activeExtraFilterCount: Int {
        var count = 0
        if diffFilter != .all { count += 1 }
        if statusGroupFilter != .all { count += 1 }
        if codingTypeFilter != nil { count += 1 }
        if riskFilter != .all { count += 1 }
        if socFilter != nil { count += 1 }
        if !tableSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { count += 1 }
        return count
    }

    var selectedModel: CodingRowDisplayModel? {
        guard let id = selectedTermID else { return nil }
        return isVisible(id) ? displayModel(for: id) : nil
    }

    var hasExportableCodedRows: Bool {
        filteredRowSummaries().contains { $0.status.exportable }
    }

    func suggestion(for termID: String) -> SearchResponse? {
        suggestionMap[termID]
    }

    var supplementingAI = false
    @ObservationIgnored private(set) var suggestionGeneration:UInt64 = 0
    func cancelSuggestion() {
        suggestionGeneration &+= 1
        isSuggesting = false; supplementingAI = false; suggestionProgress = nil
        supplementTask?.cancel()
        supplementTask = nil
        suggestTask?.cancel()
        suggestTask = nil
    }

    func cancelPendingOperationsForShutdown() {
        cancelSuggestion()
        cancelBaselineComparison()
        cancelDetail()
        cancelPendingWrites()
        tableRefresh?.cancel()
        tableRefresh = nil
        activeImportTask?.cancel()
        activeImportTask = nil
        refreshGeneration &+= 1
        isImporting = false
        isPreparingSelection = false
        isLoadingPage = false
        aiBatchProgress = nil
        aiBatchStartedAt = nil
    }

    func cancelActiveImportOperation() {
        importGeneration &+= 1
        activeImportTask?.cancel()
        activeImportTask = nil
        isImporting = false
        isPreparingSelection = false
    }

    func cancelBaselineComparison() {
        baselineGeneration &+= 1
        baselineTask?.cancel()
        baselineTask = nil
        isComparingBaseline = false
        isApplyingInherited = false
    }

    func setDiffFilter(_ filter: DiffFilter, language: TermLanguage) async {
        diffFilter = filter
        currentPage = 0
        await loadCurrentPage(language: language)
    }

    func cancelColumnMapper() {
        cancelActiveImportOperation()
        showColumnMapper = false
        document = nil
        pendingDocumentURL = nil
        mapperMode = .newImport
    }

    func clearDocumentIfNoSession() {
        cancelColumnMapper()
    }

    func clearExtraFilters() {
        diffFilter = .all
        statusFilter = .all
        statusGroupFilter = .all
        riskFilter = .all
        socFilter = nil
        tableSearch = ""
        currentPage = 0
        tableStructureToken &+= 1
    }

    var presentDomains: [CodingType] {
        var seen = Set<CodingType>()
        var ordered: [CodingType] = []
        for row in rowSummaries where !seen.contains(row.domain) {
            seen.insert(row.domain)
            ordered.append(row.domain)
        }
        return ordered
    }

    func domainSummaryCounts() -> [CodingType: (total: Int, attention: Int)] {
        var result: [CodingType: (total: Int, attention: Int)] = [:]
        for row in rowSummaries {
            var cur = result[row.domain] ?? (0, 0)
            cur.total += 1
            if row.status == .attention { cur.attention += 1 }
            result[row.domain] = cur
        }
        return result
    }

    func totalAttentionCount() -> Int {
        rowSummaries.reduce(0) { $0 + ($1.status == .attention ? 1 : 0) }
    }

    private func matches(_ row: CodingRowSummary, query q: String) -> Bool {
        guard let model = displayModel(for: row.id),
              codingTypeFilter == nil || row.domain == codingTypeFilter,
              statusGroupFilter.matches(row.status),
              socFilter == nil || row.soc?.code == socFilter,
              diffFilter.matches(diffs[row.id], decision: model.decision) else { return false }
        switch riskFilter {
        case .all: break
        case .compound: if !model.isCompound { return false }
        case .crossSOC: if !model.warningTypes.contains(.crossSOC) { return false }
        case .nonCurrent: if !model.isNonCurrent { return false }
        case .ambiguous:
            if !model.warningTypes.contains(where: { [.ambiguous, .upcodingRisk, .distinctPT].contains($0) }) { return false }
        case .eligibleExact: if !model.isEligibleForExact { return false }
        }
        if !q.isEmpty {
            let hitRaw = row.rawTerm.localizedCaseInsensitiveContains(q)
            let hitDomain = row.domain.rawValue.localizedCaseInsensitiveContains(q)
            let hitCode = [row.llt?.code, row.pt?.code, row.soc?.code].compactMap { $0 }.contains { String($0).contains(q) }
            let hitName = [row.llt, row.pt, row.soc].compactMap { $0 }.contains {
                $0.primary.localizedCaseInsensitiveContains(q) || $0.secondary.localizedCaseInsensitiveContains(q)
            }
            let hitSource = row.source.localizedCaseInsensitiveContains(q)
            if !(hitRaw || hitDomain || hitCode || hitName || hitSource) { return false }
        }
        return true
    }

    private var trimmedQuery: String { tableSearch.trimmingCharacters(in: .whitespacesAndNewlines) }

    func isVisible(_ id: String) -> Bool {
        guard session != nil, let index = modelIndices[id], rowSummaries.indices.contains(index),
              rowSummaries[index].id == id else { return false }
        if hasLegacyFilters && !filtersReviewPositions { return matches(rowSummaries[index], query:trimmedQuery) }
        if showUniqueTerms { return filteredUniqueRows().contains { $0.id == id } }
        if rowMode {
            guard let table = selectedTable else { return false }
            return visibleIndices().contains { table.rows[$0].coding?.id == id }
        }
        return matches(rowSummaries[index], query:trimmedQuery)
    }

    func filteredRowSummaries() -> [CodingRowSummary] {
        let q = trimmedQuery
        let filtered = rowSummaries.filter { matches($0, query: q) }
        return sortedRows(filtered)
    }

    private func sortedRows(_ filtered:[CodingRowSummary]) -> [CodingRowSummary] {
        guard sortColumn != .source else { return filtered }
        return filtered.sorted { a, b in
            let cmp: Int
            switch sortColumn {
            case .source:
                cmp = 0
            case .state:
                cmp = a.status.rawValue.compare(b.status.rawValue).rawValue
            case .rawTerm:
                cmp = a.rawTerm.localizedStandardCompare(b.rawTerm).rawValue
            case .codingType:
                cmp = a.domain.rawValue.compare(b.domain.rawValue).rawValue
            case .occurrenceCount:
                cmp = a.occurrenceCount == b.occurrenceCount ? 0 : (a.occurrenceCount < b.occurrenceCount ? -1 : 1)
            case .score:
                cmp = a.risk.rawValue.compare(b.risk.rawValue).rawValue
            case .primarySOC:
                cmp = (a.soc?.primary ?? "").localizedStandardCompare(b.soc?.primary ?? "").rawValue
            }
            if cmp != 0 { return sortAscending ? (cmp < 0) : (cmp > 0) }
            return a.id < b.id
        }
    }

    func selectDomain(_ domain: CodingType?, currentTopRowID: String? = nil) {
        if let anchor = currentTopRowID ?? selectedTermID, isVisible(anchor) {
            domainScrollRowIDs[codingTypeFilter] = anchor
        }
        codingTypeFilter = domain
        selectedRowIDs.removeAll()
        pendingScrollRowID = domainScrollRowIDs[domain].flatMap { isVisible($0) ? $0 : nil }
        tableStructureToken &+= 1
        currentPage = 0
        Task { await refreshDomainStats() }
    }

    func refreshDomainStats() async {
        guard let session else {
            domainStats = [:]
            return
        }
        let scope = domainScope
        let stats = await session.statistics(scope: scope)
        if self.session === session && self.exportScopeKey == scopeKey(scope) {
            domainStats = stats
        }
    }

    private var exportScopeKey: String { codingTypeFilter?.rawValue ?? "__ALL__" }
    private func scopeKey(_ scope: CodingScope) -> String {
        switch scope {
        case .all: return "__ALL__"
        case .domain(let d): return d.rawValue
        case .positions(let keys,_): return "positions:\(keys.count)"
        case .ids(let s): return "ids:\(s.count)"
        }
    }

    func displayModel(for termID: String) -> CodingRowDisplayModel? {
        guard let index = modelIndices[termID], allRowModels.indices.contains(index) else { return nil }
        return allRowModels[index]
    }

    func toggleSort(column: CodingSortColumn) {
        if sortColumn == column {
            if sortAscending { sortAscending = false } else { sortColumn = .source; sortAscending = true }
        } else {
            sortColumn = column
            sortAscending = true
        }
        currentPage = 0
    }

    func resetSessionUI() {
        cancelSuggestion()
        cancelBaselineComparison()
        refreshGeneration &+= 1
        session = nil
        sortColumn = .source; sortAscending = true
        showBatchAcceptSheet = false; showBatchNoteSheet = false; showExportSummarySheet = false
        recodeTarget = nil; diagnosticBanner = nil; draftMismatch = nil
        rowSummaries = []; lastDelta = nil; codingTypeFilter = nil
        domainStats = [:]; domainScrollRowIDs = [:]; pendingScrollRowID = nil
        clearExtraFilters()
        cancelDetail()
        tableStructureToken &+= 1
        summary = nil
        diffFilter = .all
        diffs = [:]
        diffDisplayInfos = [:]
        baselineMatchMode = nil
        diffSummary = nil
        baselineDismissed = false
        inheritedDecisionCount = 0
        hasSubjectIDValues = false
        showTermMatchInheritSheet = false
        inheritConfirmScope = .allEligible
        sourceFilename = ""
        boundDictionary = nil
        sessionStatus = .ready
        columnOverrides = []
        selectedMetaColumns = []
        pagedRows = []
        allRowModels = []
        suggestionMap.removeAll()
        totalFilteredRows = 0
        currentPage = 0
        availableSOCCodes = []
        selectedTermID = nil
        selectedRowIDs.removeAll()
        lastClickedRowID = nil
        expandedOccurrenceIDs.removeAll()
        occurrencesPages.removeAll()
        loadingOccurrenceIDs.removeAll()
        hasUnsavedHumanEdits = false
        lastBatchResult = nil
        inspectorOwnerTermID = nil
        inspectorIsExplicitCandidate = false
        resetV24ViewState()
        onContextChanged?()
    }

    /// Synchronizes summary, metadata, and precomputed display models from the session actor.
    func refreshFromSession(
        reader: Mdx2Reader,
        rebuildSuggestionsCache: Bool = true,
        currentIdentity: @escaping @MainActor () -> DictionaryIdentity? = { nil }
    ) async {
        guard let session else { return }
        refreshGeneration &+= 1
        let gen = refreshGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let snap = await session.snapshot()
        let rows = await session.summaries(scope:.all)
        let isDirty = await session.isDirty
        guard self.refreshGeneration == gen,
              self.session === session,
              DictionaryIdentity(reader: reader) == expectedIdentity else { return }
        if let active = currentIdentity(), active != expectedIdentity { return }

        summary = snap.summary
        inheritedDecisionCount = snap.items.reduce(0) { $0 + ($1.decision.inheritedFromBaseline ? 1 : 0) }
        hasSubjectIDValues = snap.items.contains { item in
            item.term.occurrences.contains { occ in
                occ.metadata.contains { meta in
                    !meta.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                    Self.isSubjectIDMetadataName(meta.name)
                }
            }
        }
        if baselineDismissed {
            diffSummary = nil
            diffs = [:]
            diffDisplayInfos = [:]
            baselineMatchMode = nil
        } else {
            diffSummary = snap.diffSummary
            diffs = Dictionary(uniqueKeysWithValues: snap.items.compactMap { item in item.diff.map { (item.term.id, $0) } })
            baselineMatchMode = diffs.values.first?.matchMode
        }
        sourceFilename = snap.sourceFilename
        boundDictionary = snap.dictionary
        sessionStatus = snap.status
        columnOverrides = snap.columnOverrides
        selectedMetaColumns = snap.selectedMetaColumns
        hasUnsavedHumanEdits = isDirty

        if rebuildSuggestionsCache {
            var sMap = [String: SearchResponse]()
            sMap.reserveCapacity(snap.items.count)
            for item in snap.items {
                if let resp = item.suggestion {
                    sMap[item.term.id] = resp
                }
            }
            suggestionMap = sMap
        }

        let currentSuggestions = suggestionMap
        let computeDiffInfos = !baselineDismissed
        let models = Task.detached(priority: .userInitiated) { () -> ([CodingRowDisplayModel], [UInt32], [String: CodingDiffDisplayInfo]) in
            var socSet = Set<UInt32>()
            var result: [CodingRowDisplayModel] = []
            var diffInfos = [String: CodingDiffDisplayInfo]()
            result.reserveCapacity(snap.items.count)
            for (idx, item) in snap.items.enumerated() {
                if computeDiffInfos, let diff = item.diff {
                    diffInfos[item.term.id] = CodingDiffDisplayInfo(
                        previousLLTTerm: diff.previousLLTCode.flatMap { reader.term(code: $0, level: .llt) },
                        previousPTTerm: diff.previousPTCode.flatMap { reader.term(code: $0, level: .pt) },
                        currentPTTerm: diff.currentPTCode.flatMap { reader.term(code: $0, level: .pt) }
                    )
                }
                let sug = currentSuggestions[item.term.id] ?? item.suggestion
                let isCompound = sug?.compoundAlert != nil
                let suppressDefaultCode = isCompound && item.decision.state != .modified
                let topHit = sug?.hits.first
                let llt: MedDRATerm? = suppressDefaultCode ? nil : (rows[idx].llt.flatMap { reader.term(code:$0.code,level:.llt) })
                let pt: MedDRATerm? = suppressDefaultCode ? nil : llt.flatMap { reader.term(code: $0.parentPT, level: .pt) }
                let soc: PrimarySOC? = suppressDefaultCode ? nil : (llt.flatMap { reader.primarySOC(for: $0) } ?? topHit?.primarySOC)
                if let soc { socSet.insert(soc.code) }
                let warnings = sug?.hits.compactMap { $0.clinicalWarning?.type } ?? []
                let uniqueWarnings = warnings.reduce(into: [ClinicalWarningType]()) { acc, w in
                    if !acc.contains(w) { acc.append(w) }
                }
                let isEligible = item.decision.state == .pending && !isCompound && (sug?.hits.contains(where: \.isEligibleForExactBatchAccept) == true)
                result.append(
                    CodingRowDisplayModel(
                        id: item.term.id,
                        rawTerm: item.term.rawTerm,
                        codingType: item.term.codingType,
                        occurrenceCount: item.term.occurrences.count,
                        decision: item.decision,
                        displayLLT: llt,
                        displayPT: pt,
                        displaySOC: soc,
                        suggestion: sug,
                        isCompound: isCompound,
                        topHit: topHit,
                        warningTypes: uniqueWarnings,
                        score: topHit?.score ?? -1,
                        isEligibleForExact: isEligible,
                        removedModifiers: sug?.plan.removedModifiers ?? [],
                        coreQuery: sug?.plan.core ?? "",
                        sourceOrder: idx
                    )
                )
            }
            return (result, socSet.sorted(), diffInfos)
        }
        let computed = await models.value
        guard self.refreshGeneration == gen, self.session === session else { return }
        if let active = currentIdentity(), active != expectedIdentity { return }

        rowSummaries = rows; lastDelta = nil
        tableStructureToken &+= 1
        allRowModels = computed.0
        cancelPendingWrites()
        modelIndices = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($0.element.id, $0.offset) })
        availableSOCCodes = computed.1
        diffDisplayInfos = computeDiffInfos ? computed.2 : [:]
        rebuildPage()
        onContextChanged?()
        await refreshDomainStats()
        await refreshTables()
    }

    func apply(_ delta:CodingRowDelta,reader:Mdx2Reader,refresh:Bool = true) {
        if refresh { scheduleTableRefresh() }
        let i = delta.index, row = delta.row
        guard rowSummaries.indices.contains(i), rowSummaries[i].id == row.id else { return }
        if delta.decision.state == .pending && allRowModels[i].decision.updatedAt > delta.decision.updatedAt { return }
        let wasVisible = isVisible(row.id)
        rowSummaries[i] = row
        lastDelta = delta
        summary = delta.summary
        if codingTypeFilter == row.domain {
            domainStats = delta.counts
        } else if codingTypeFilter == nil {
            Task { await refreshDomainStats() }
        }
        let old = allRowModels[i], d = delta.decision
        if old.decision != d { hasUnsavedHumanEdits = true }
        if old.decision.inheritedFromBaseline != d.inheritedFromBaseline { inheritedDecisionCount += d.inheritedFromBaseline ? 1 : -1 }
        let llt = row.llt.flatMap { reader.term(code:$0.code, level:.llt) }
        let updated = CodingRowDisplayModel(id:row.id,rawTerm:row.rawTerm,codingType:row.domain,occurrenceCount:row.occurrenceCount,
            decision:d,displayLLT:llt,displayPT:row.pt.flatMap { reader.term(code:$0.code,level:.pt) },
            displaySOC:llt.flatMap { reader.primarySOC(for:$0) },suggestion:old.suggestion,isCompound:old.isCompound,
            topHit:old.topHit,warningTypes:old.warningTypes,score:old.score,isEligibleForExact:d.state == .pending && old.topHit?.isEligibleForExactBatchAccept == true,
            removedModifiers:old.removedModifiers,coreQuery:old.coreQuery,sourceOrder:i)
        allRowModels[i] = updated
        if wasVisible != isVisible(row.id) {
            cancelPendingWrites()
            tableStructureToken &+= 1
            rebuildPage()
        } else if let index = pagedRows.firstIndex(where:{ $0.id == row.id }) {
            pagedRows[index] = updated
        }
    }

    private static let subjectIDAliases: Set<String> = Set([
        "SUBJID", "USUBJID", "SUBJECT", "SUBJECTID", "SUBJECTNO", "SUBJECTNUMBER", "SUBJECTCODE", "SUBJNO",
        "SCREENINGNO", "SCREENNO", "SCRNO", "PARTICIPANTID",
        "参与者编号", "参与者ID", "参与者代码", "受试者筛选编号", "筛选编号", "受试者ID", "受试者代码", "受试者号", "受试者编号", "筛选号"
    ])

    private static func normalizeHeaderKey(_ text: String) -> String {
        text.uppercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func isSubjectIDMetadataName(_ name: String) -> Bool {
        guard !ListingParser.isSensitiveHeader(name) else { return false }
        let normalized = normalizeHeaderKey(name)
        if subjectIDAliases.contains(normalized) { return true }
        guard name.contains(where: { "（([/".contains($0) }) else { return false }
        if ["首次筛选", "原筛选", "旧编号", "重筛", "DSSUBJID", "PREVIOUS", "PRIOR", "ORIGINAL"].contains(where: normalized.contains) {
            return false
        }
        let openChars = CharacterSet(charactersIn: "([（")
        let closeChars = CharacterSet(charactersIn: ")]）")
        if let openRange = name.rangeOfCharacter(from: openChars, options: .backwards),
           let closeRange = name.rangeOfCharacter(from: closeChars, options: .backwards),
           openRange.upperBound < closeRange.lowerBound {
            let oid = String(name[openRange.upperBound..<closeRange.lowerBound])
            if subjectIDAliases.contains(normalizeHeaderKey(oid)) { return true }
        }
        let label = name.components(separatedBy: " / ").last ?? name
        let prefix = String(label.prefix { !"([（".contains($0) })
        return subjectIDAliases.contains(normalizeHeaderKey(prefix))
    }

    func cancelDetail() {
        detailTask?.cancel()
        detailTask = nil
        rowDetailGeneration &+= 1
        isLoadingRowDetail = false
        activeRowDetail = nil
    }

    private func invalidateFocus() {
        cancelDetail()
        selectedTermID = nil
        inspectorOwnerTermID = nil
        inspectorIsExplicitCandidate = false
        showEmbeddedInspector = false
        recodeTarget = nil
        onContextChanged?()
    }

    // Keep actor work cancellable across a change of session or visible rows.
    // CodingSession checks cancellation immediately before committing staged decisions.
    @ObservationIgnored private var pendingWrites: [UUID: () -> Void] = [:]
    private func cancelPendingWrites() {
        for cancel in pendingWrites.values { cancel() }
        pendingWrites.removeAll()
    }

    func withVisibleRows<T: Sendable>(_ ids: [String], session: CodingSession,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard self.session === session, ids.allSatisfy(isVisible) else { throw CodingError.superseded }
        let id = UUID()
        let work = Task {
            try Task.checkCancellation()
            return try await operation()
        }
        pendingWrites[id] = { work.cancel() }
        defer { pendingWrites[id] = nil }
        return try await withTaskCancellationHandler(operation: { try await work.value }, onCancel: { work.cancel() })
    }

    private func filtersChanged() {
        cancelPendingWrites()
        currentPage = 0
        tableStructureToken &+= 1
        rebuildPage()
    }

    private func rebuildPage() {
        let visible = filteredRowSummaries()
        totalFilteredRows = visible.count
        let size = max(1, pageSize)
        currentPage = min(max(0, currentPage), max(0, visible.count - 1) / size)
        pagedRows = visible.dropFirst(currentPage * size).prefix(size).compactMap { displayModel(for: $0.id) }
        selectedRowIDs = selectedRowIDs.filter(isVisible)
        if let anchor = lastClickedRowID, !isVisible(anchor) { lastClickedRowID = nil }
        if let target = recodeTarget, !isVisible(target.termID) { recodeTarget = nil }
        if [selectedTermID, inspectorOwnerTermID, activeRowDetail?.summary.id].compactMap({ $0 }).contains(where: { !isVisible($0) }) {
            invalidateFocus()
        }
    }

    func loadCurrentPage(language: TermLanguage = .bilingual) async {
        rebuildPage()
        if selectedTermID == nil { selectedTermID = pagedRows.first?.id }
        onContextChanged?()
    }

    func toggleOccurrenceExpansion(termID: String) {
        if expandedOccurrenceIDs.contains(termID) {
            expandedOccurrenceIDs.remove(termID)
        } else {
            expandedOccurrenceIDs.insert(termID)
            if occurrencesPages[termID] == nil {
                Task { await loadOccurrences(termID: termID, offset: 0) }
            }
        }
    }

    func loadOccurrences(termID: String, offset: Int, limit: Int = 50) async {
        guard let session else { return }
        loadingOccurrenceIDs.insert(termID)
        let page = await session.occurrencesPage(termID: termID, offset: offset, limit: limit)
        guard self.session === session else { return }
        loadingOccurrenceIDs.remove(termID)
        guard isVisible(termID) else { return }
        if offset == 0 {
            occurrencesPages[termID] = UIOccurrencePage(items: page.items, total: page.total)
        } else if let existing = occurrencesPages[termID] {
            occurrencesPages[termID] = UIOccurrencePage(items: existing.items + page.items, total: page.total)
        } else {
            occurrencesPages[termID] = UIOccurrencePage(items: page.items, total: page.total)
        }
    }

    func handleRowMultiSelect(rowID: String, modifiers: NSEvent.ModifierFlags) {
        guard isVisible(rowID) else { return }
        if modifiers.contains(.shift), let anchor = lastClickedRowID,
           let aIdx = pagedRows.firstIndex(where: { $0.id == anchor }),
           let bIdx = pagedRows.firstIndex(where: { $0.id == rowID }) {
            let range = min(aIdx, bIdx)...max(aIdx, bIdx)
            for idx in range { selectedRowIDs.insert(pagedRows[idx].id) }
        } else if modifiers.contains(.command) {
            if selectedRowIDs.contains(rowID) {
                selectedRowIDs.remove(rowID)
            } else {
                selectedRowIDs.insert(rowID)
            }
        }
        lastClickedRowID = rowID
        selectedTermID = rowID
        onContextChanged?()
    }

    func pruneSelectionToFilteredRows() {
        guard !selectedRowIDs.isEmpty else { return }
        let allowed = Set(allFilteredRowIDs())
        selectedRowIDs.formIntersection(allowed)
    }

    func toggleCheckbox(rowID: String) {
        guard isVisible(rowID) else { return }
        if selectedRowIDs.contains(rowID) {
            selectedRowIDs.remove(rowID)
        } else {
            selectedRowIDs.insert(rowID)
        }
        lastClickedRowID = rowID
        selectedTermID = rowID
        onContextChanged?()
    }

    func toggleSelectAllOnPage() {
        let pageIDs = Set(pagedRows.map(\.id))
        if !pageIDs.isEmpty && pageIDs.isSubset(of: selectedRowIDs) {
            selectedRowIDs.subtract(pageIDs)
        } else {
            selectedRowIDs.formUnion(pageIDs)
        }
    }

    var hasLegacyFilters: Bool {
        statusGroupFilter != .all || riskFilter != .all || socFilter != nil || diffFilter != .all || codingTypeFilter != nil
    }
    func allFilteredRowIDs() -> [String] {
        if hasLegacyFilters && !filtersReviewPositions { return filteredRowSummaries().map(\.id) }
        if rowMode, let table = selectedTable {
            var seen = Set<String>()
            return visibleIndices().compactMap { table.rows[$0].coding?.id }.filter { seen.insert($0).inserted }
        }
        return showUniqueTerms ? filteredUniqueRows().map(\.id) : filteredRowSummaries().map(\.id)
    }

    enum ResultRange { case filtered, selected, domain, all }
    func snapshotIDs(_ range: ResultRange) -> [String] {
        switch range {
        case .filtered: return allFilteredRowIDs()
        case .selected: return scopedIDs(Array(selectedRowIDs))
        case .domain:
            let domain = codingTypeFilter ?? columnOverrides.first { $0.sheetName == selectedSheetName && $0.columnIndex == targetColumnIndex }?.codingType
            return rowSummaries.filter { domain == nil || $0.domain == domain }.map(\.id)
        case .all: return rowSummaries.map(\.id)
        }
    }
    struct ExportPlan {
        let rows:[EffectiveOccurrence], scope:CodingScope
    }
    func exportPlan(_ range:ResultRange, checkRevision:Bool = true) -> ExportPlan {
        let ids = Set(snapshotIDs(range))
        let items: [EffectiveOccurrence]
        if rowMode && (range == .filtered || range == .selected) {
            let name = selectedSheetName ?? ""
            let selection = selectedOriginalRowsBySheet[name] ?? []
            let numbers = Set(visibleIndices().compactMap { selectedTable?.rows[$0].originalRowNumber })
            items = effectiveRows.filter {
                let o = $0.occurrence
                return o.sheet == name && o.column == targetColumnIndex && numbers.contains(o.row) &&
                    ((workbenchMode == .review && range == .filtered) ||
                     (range == .selected && !selection.isEmpty ? selection.contains(o.row) : ids.contains($0.row.id)))
            }
        } else {
            items = effectiveRows.filter {
                ids.contains($0.row.id) && (range == .all || range == .domain || uniqueSheetScope == nil || $0.occurrence.sheet == uniqueSheetScope)
            }
        }
        return ExportPlan(rows:items,scope:.positions(Set(items.map { OccurrenceKey($0.occurrence) }),expected:checkRevision ? revisionToken : nil))
    }
    func exportScope(_ range:ResultRange = .filtered) -> CodingScope { exportPlan(range,checkRevision:false).scope }
    private var domainScope: CodingScope { codingTypeFilter.map(CodingScope.domain) ?? .all }
    func scopedIDs(_ explicit:[String]?) -> [String] {
        let visible = allFilteredRowIDs()
        let selected = explicit.map(Set.init) ?? selectedRowIDs
        if selected.isEmpty && explicit == nil { return visible }
        return visible.filter(selected.contains)
    }
    func eligibleInheritance(_ ids:[String]) -> [String] {
        let allowed = Set(ids)
        return allRowModels.filter { allowed.contains($0.id) && $0.decision.state == .pending && diffs[$0.id]?.category == .unchangedInherited }.map(\.id)
    }

    func allCachedModels() -> [CodingRowDisplayModel] { allRowModels }
}

// MARK: - Root Application State
@MainActor
@Observable
final class AppState {
    let library: MedDRALibrary
    let cacheDirectory: URL
    private let prefsStore: PreferencesStore

    // Dictionary state
    var roots: [URL] = []
    var hasDiscoveredLibrary: Bool { !releases.isEmpty || selectedRelease != nil || activeReader != nil }
    var isUsingSharedReadOnlyDictionary: Bool { roots.isEmpty && (!releases.isEmpty || selectedRelease != nil) }
    var releases: [MedDRARelease] = []
    var discoveryWarnings: [String] = []
    var selectedRelease: MedDRARelease?
    var pendingRelease: MedDRARelease?
    var activeReader: Mdx2Reader?
    var searchEngine: SearchEngine?
    var isScanning: Bool = false
    var isBuildingIndex: Bool = false
    var isSwitchingRelease: Bool { pendingRelease != nil && activeReader != nil }
    @ObservationIgnored private(set) var scanTask:Task<Void,Never>?
    @ObservationIgnored private var scanGeneration:UInt64 = 0
    private enum ScanIntent { case startup(String?), refresh, adding([URL]) }
    let globalDecisionStore: DecisionStore
    let projectStore: ProjectStore
    private(set) var projects = [StudyProject]()
    private(set) var selectedProject: StudyProject?
    private(set) var projectBatches = [StudyBatchRecord]()
    private(set) var projectQueries = [StudyQueryRecord]()
    private(set) var projectDecisionStore: DecisionStore?
    var projectID: UUID? { selectedProject?.id }
    var projectDictionaryMismatch: Bool { selectedProject.map { $0.dictionary != activeIdentity } ?? false }
    var decisionStore: DecisionStore { projectDecisionStore ?? globalDecisionStore }
    var activeBatch: StudyBatchRecord? {
        projectBatches.first { $0.id == coding.session?.batchID }
    }
    private(set) var workbenchMode: WorkbenchMode {
        get { coding.workbenchMode }
        set { coding.workbenchMode = newValue }
    }
    private(set) var workbenchGroups = [ConsistencyGroup]()
    private(set) var pendingLocation: StudyQueryRecord?
    private var batchOwners = [UUID:UUID]()
    private var projectGeneration = 0
    #if INTERNAL_DGX
    private(set) var candidatePipeline: TwoStageCodingOrchestrator?
    #else
    var candidatePipeline: CodingPipeline? { nil }
    #endif
    var pendingGlobalConflict: Promotion?
    var showingProjectOverview: Bool = true
    var showNewProjectSheet: Bool = false
    var editingProject: StudyProject? = nil
    var showArchiveTempBatchSheet: Bool = false
    var projectOverviewTab: ProjectOverviewTab = .batches
    var decisionLibraryScope: DecisionLibraryScope = .global
    @ObservationIgnored var pendingBindForLocation: Bool = false

    var aiClient = LLMClient() {
        didSet { coding.cancelSuggestion(); quickTask?.cancel(); Task { await oldValue.cancelAll() } }
    }
    var taskShelf = TaskShelf()
    var auditSuggestions:[ReviewRowID:AIRecommendation] = [:]
    var audit:AuditEngine?
    var quick:QuickCoding?
    @ObservationIgnored private var quickTask:Task<[CodingRowSummary],Error>?
    @ObservationIgnored var auditTask:Task<AuditEngine,Error>?

    func runQuick(_ text:String,domain:CodingType) async throws -> [CodingRowSummary] {
        guard let reader = activeReader, !isSwitchingRelease, !projectDictionaryMismatch else { throw CodingError.superseded }
        quickTask?.cancel()
        let run = try QuickCoding(text,domain:domain,reader:reader)
        quick = run
        let client = isAIConfigured ? aiClient : nil
        let task = Task { [decisionStore,candidatePipeline] in
            try await run.run(store:decisionStore,client:client,pipeline:candidatePipeline)
        }
        quickTask = task
        let result = try await task.value
        guard !task.isCancelled, activeReader === reader, quick?.session === run.session else { throw CodingError.superseded }
        if let batch = await run.session.lastAIBatch, batch.failed > 0, quick?.session === run.session {
            showToast(batch.message,severity:.p2)
        }
        return result
    }

    func startAudit(document:ListingDocument,sheets:Set<String>? = nil) async throws {
        guard let reader = activeReader, !isSwitchingRelease else { throw CodingError.superseded }
        auditTask?.cancel()
        let task = Task.detached { try AuditEngine(document:document,reader:reader,sheets:sheets) }
        auditTask = task
        let result = try await task.value
        guard !task.isCancelled, activeReader === reader else { throw CodingError.superseded }
        guard !result.rows.isEmpty else { throw CodingError.invalidDecision("未找到可审核的编码记录。") }
        captureView(.audit)
        try taskShelf.open(.audit(result),count:result.rows.count,dictionary:result.dictionary,sourceFilename:document.sourceFilename)
        resetAudit()
        audit = result
        if let projectID { batchOwners[result.session.batchID] = projectID }
        auditSourceFilename = document.sourceFilename
    }

    private func cancelDictionaryWork() {
        quickTask?.cancel(); auditTask?.cancel()
        coding.cancelSuggestion()
        Task { [aiClient] in await aiClient.cancelAll() }
    }

    func cancelBackgroundWorkForWindowCloseOrTermination() {
        cancelDictionaryWork()
        coding.cancelPendingOperationsForShutdown()
        scanTask?.cancel(); scanTask = nil
        buildTask?.cancel(); buildTask = nil
        toastTask?.cancel(); toastTask = nil
        rootSheetTransitionTask?.cancel(); rootSheetTransitionTask = nil
        search.searchTask?.cancel(); search.searchTask = nil
        lastAIBatch = nil
    }
    var buildProgress: UIBuildProgress?
    var buildError: String?
    var cachedVersions: [String] = []
    var cacheDiskBytes: Int64 = 0

    // Shell / UI state
    var activeTab: WorkspaceTab = .search
    var lookupSubTab: LookupSubTab = .search
    var trafficLightMidY: CGFloat = 26
    var trafficLightTrailingX: CGFloat = 70
    var isFullScreen: Bool = false
    var highlightedReleaseSignature: String? = nil
    var appearance: AppAppearance = .system
    var language: TermLanguage = .bilingual
    var inspectorWidth: Double = 380
    var codingInspectorWidth: Double = 380
    var browseSidebarWidth: Double = 276
    var showBrowseSidebar: Bool = true
    var showInspector: Bool = true
    var inspectorSelection: InspectorSelection?
    var inspectorReloadToken: Int = 0
    var inspectorScrollRequest: ScrollRequest?

    // Quick Coding UI state
    var quickInputText: String = ""
    var quickDomain: CodingType = .ae
    var quickRows: [CodingRowSummary] = []
    var isRunningQuick: Bool = false
    var quickError: String? = nil
    var quickRecodeTarget: RecodeTarget? = nil

    // Audit Workbench UI state
    var auditViewMode: AuditViewMode = .rowCheck
    var auditRiskFilter: AuditRiskFilter = .all
    var auditDomainFilter: CodingType? = nil
    var auditSearch: String = ""
    func auditRows(in range: CodingState.ResultRange, selected: Set<ReviewRowID> = []) -> [AuditRow] {
        guard let audit else { return [] }
        let q = auditSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return audit.rows.filter { row in
            if range == .all { return true }
            if let domain = auditDomainFilter, row.domain != domain { return false }
            if range == .domain { return true }
            if range == .selected && !selected.contains(row.id) { return false }
            if range == .filtered {
                if let group = auditConsistencyFilter, !group.ids.contains(row.id) { return false }
                if auditResolvedOnlyFilter && auditResolutions[row.id] == nil { return false }
            }
            switch auditRiskFilter {
            case .all: break
            case .actionable: if row.risk == .ok { return false }
            case .p0: if row.risk != .p0 { return false }
            case .p1: if row.risk != .p1 { return false }
            case .p2: if row.risk != .p2 { return false }
            case .ok: if row.risk != .ok { return false }
            }
            return q.isEmpty || row.rawTerm.localizedCaseInsensitiveContains(q)
                || row.submittedLLT.map(String.init)?.contains(q) == true
                || row.findings.contains { $0.reason.localizedCaseInsensitiveContains(q) }
        }
    }
    var auditSelectedRowID: ReviewRowID? = nil
    var auditResolutions: [ReviewRowID: AuditResolution] = [:]
    var auditConsistencyGroups: [ConsistencyGroup] = []
    var auditConsistencyFilter: (title: String, ids: Set<ReviewRowID>)? = nil
    var auditResolvedOnlyFilter: Bool = false
    var auditUndoBatches: [[ReviewRowID]] = []
    var auditCanUndo: Bool { !auditUndoBatches.isEmpty }
    var isAuditVersionMismatch: Bool {
        guard let audit else { return false }
        guard !isSwitchingRelease, let active = activeIdentity else { return false }
        return audit.dictionary != active
    }
    var auditRevision: UInt64 = 0
    var isStartingAudit: Bool = false
    var auditSourceFilename: String = ""
    var auditLastListingURL: URL? = nil
    var auditPendingDocument: ListingDocument? = nil
    var auditRecodeTarget: RecodeTarget? = nil
    var auditError: String? = nil
    var showAuditExportSheet: Bool = false
    @ObservationIgnored var sessionSourceURLs: [UUID: URL] = [:]
    var pendingColdLoadPrompt: (revision: UInt64, title: String, confirmLabel: String, message: String, retry: () -> Void)? = nil

    // Decision Library revision trigger
    var decisionRevision: UInt64 = 0

    @ObservationIgnored private var resolver: CredentialResolver?
    @ObservationIgnored private var restoringAI = true
    private(set) var credentialSource: CredentialSource = .missing
    private(set) var aiEnabledExplicit: Bool?
    #if INTERNAL_DGX
    private var fastTriagePreference: Bool?
    private(set) var fastTriageAvailable = false
    var enableFastTriage: Bool {
        get { fastTriageAvailable && (fastTriagePreference ?? true) }
        set {
            guard fastTriageAvailable, newValue != enableFastTriage else { return }
            fastTriagePreference = newValue
            rebuildAIClient()
        }
    }
    #endif
    var aiEnabled = false {
        didSet {
            guard !restoringAI else { return }
            aiEnabledExplicit = aiEnabled
            rebuildAIClient()
        }
    }
    var endpointID:EndpointID = .cms { didSet { if endpointID != oldValue { resetAICredential() } } }
    #if INTERNAL_DGX
    private var dgxModelID = LLMPreset.dgx.model
    var modelID: String {
        get { currentAIPreset.model }
        set {
            guard endpointID == .dgx, let model = DGXModel.find(newValue), model.id != dgxModelID else { return }
            dgxModelID = model.id
            rebuildAIClient()
        }
    }
    #else
    var modelID: String { currentAIPreset.model }
    #endif
    var effortByModel = [String:String]() { didSet { rebuildAIClient() } }
    var aiCustomURL = "" { didSet { resetAICredential() } }
    var aiCustomModel = "" { didSet { rebuildAIClient() } }
    var aiApiKey = "" { didSet { rebuildAIClient() } }
    var aiPresetIndex:Int {
        get { EndpointID.allCases.firstIndex(of:endpointID)! }
        set { if EndpointID.allCases.indices.contains(newValue) { endpointID = EndpointID.allCases[newValue] } }
    }
    private(set) var aiConfigRevision:UInt64 = 0
    var aiPresetID:String { "\(endpointID.rawValue)-\(aiConfigRevision)" }
    var aiTestStatus:String?
    var aiAvailableModels = [String]()
    var aiTesting = false
    var lastAIBatch:AIBatchResult?
    var currentAIPreset:LLMPreset {
        if endpointID == .custom {
            return LLMPreset(name:endpointID.title,baseURL:endpointID.url(custom:aiCustomURL) ?? URL(fileURLWithPath:"/"),model:aiCustomModel.trimmingCharacters(in:.whitespacesAndNewlines))
        }
        #if INTERNAL_DGX
        if endpointID == .cms { return .cms }
        var preset = LLMPreset.dgx
        preset.model = dgxModelID
        return preset
        #else
        return .cms
        #endif
    }
    var credentialStatus:String {
        if !aiApiKey.isEmpty { return "使用临时密钥" }
        switch credentialSource {
        case .keychainOverride: return "使用钥匙串密钥"
        case .envFile,.environment: return "已从本机环境自动识别密钥（可覆盖）"
        case .missing: return "未配置密钥"
        case .permissionError: return LLMClient.Failure.permission.localizedDescription
        }
    }
    enum AIAvailabilityState: Equatable {
        case configured, disabled, missingCMSKey, incompleteGateway, missingGatewayKey
    }
    var aiAvailabilityState: AIAvailabilityState {
        guard aiEnabled else { return .disabled }
        guard endpointID.url(custom: aiCustomURL) != nil, !modelID.isEmpty else { return .incompleteGateway }
        if aiClient.enabled { return .configured }
        return endpointID == .cms ? .missingCMSKey : .missingGatewayKey
    }
    var isAIConfigured: Bool { aiAvailabilityState == .configured }
    var aiUnconfiguredReason: String? {
        switch aiAvailabilityState {
        case .configured: return nil
        case .disabled: return "AI 辅助未开启"
        case .missingCMSKey: return "未配置 CMS 网关密钥"
        case .incompleteGateway: return "请填写有效的 HTTPS 接口地址和模型 ID"
        case .missingGatewayKey: return "未填写网关密钥"
        }
    }
    func openAISettings() {
        openRootSheet(.settings, settingsSection: .ai)
    }
    var aiStatusSummary:String {
        guard isAIConfigured else { return "未配置 AI" }
        switch endpointID {
        #if INTERNAL_DGX
        case .dgx: return "DGX · \(currentAIPreset.model)"
        #endif
        case .cms: return "CMS · \(LLMPreset.cmsModel)"
        case .custom: return "通用网关 · \(currentAIPreset.model)"
        }
    }
    func handleColdLoadConfirmation(retry: @escaping () -> Void) {
        let bound = coding.session, auditSession = audit
        let isMedicalWake = currentAIPreset.model == "lingsante"
        pendingColdLoadPrompt = (
            revision: aiConfigRevision,
            title: isMedicalWake ? "确认唤醒医疗多模态模型？" : "确认切换模型？",
            confirmLabel: isMedicalWake ? "继续唤醒并执行" : "继续切换并执行",
            message: isMedicalWake
                ? "将唤醒独立医疗多模态模型（约 5 秒），不影响主力模型，是否继续？"
                : "切换模型约需 1–3 分钟，将暂时替换当前主力模型，是否继续？",
            retry: { [weak self] in
                guard let self, self.coding.session === bound, self.audit === auditSession else { return }
                self.aiClient.withConfirmedLoad(retry)
            }
        )
    }
    func confirmPendingColdLoad() {
        guard let prompt = pendingColdLoadPrompt else { return }
        pendingColdLoadPrompt = nil
        do {
            try confirmColdLoad(for: prompt.revision)
            prompt.retry()
        } catch {
            showToast(error.localizedDescription, severity: .p1)
        }
    }
    func resetAICredential() { aiApiKey = "" }
    func saveAIOverride(_ key:String?) throws {
        guard let resolver else { throw LLMClient.Failure.unavailable }
        try resolver.setOverride(key,for:endpointID,custom:aiCustomURL)
        resetAICredential()
    }
    func confirmColdLoad(for revision:UInt64) throws {
        guard revision == aiConfigRevision else { throw CodingError.superseded }
    }
    func rebuildAIClient(persist:Bool = true) {
        guard !restoringAI else { return }
        aiConfigRevision &+= 1
        aiTesting = false; aiTestStatus = nil; aiAvailableModels = []; lastAIBatch = nil
        let credential = aiApiKey.isEmpty ? resolver?.resolve(endpointID,custom:aiCustomURL) : nil
        credentialSource = credential?.source ?? .missing
        let key = aiApiKey.isEmpty ? credential?.key ?? "" : aiApiKey
        let preset = currentAIPreset
        aiClient = LLMClient(enabled:aiEnabled,preset:preset,apiKey:key,effort:effortByModel[preset.model],
            permissionError:aiApiKey.isEmpty && credentialSource == .permissionError)
        #if INTERNAL_DGX
        let dgx = endpointID == .custom || TwoStageCodingOrchestrator.externalDistribution ? nil : resolver?.resolve(.dgx)
        fastTriageAvailable = EndpointID.dgx.url() != nil && dgx?.available == true
        candidatePipeline = dgx.flatMap {
            TwoStageCodingOrchestrator.fastTriage(stage2: aiClient, endpointID: endpointID,
                                                   credential: $0, enabled: enableFastTriage)
        }
        #endif
        if persist { savePreferences() }
    }

    func notifyDecisionStoreChanged() {
        decisionRevision &+= 1
    }

    func auditActionableCount() -> Int {
        guard let audit else { return 0 }
        return audit.rows.reduce(0) { acc, row in
            if auditResolutions[row.id] != nil { return acc }
            return acc + (row.risk == .ok ? 0 : 1)
        }
    }

    // Navigation history stack (⌘[ / ⌘] + cross-workspace return pill)
    var navigationBackStack: [NavigationContext] = []
    var navigationForwardStack: [NavigationContext] = []

    var activeRootSheet: ActiveRootSheet? = nil
    var binHistoryTab: BinHistoryTab = .bin
    var settingsSection: SettingsSectionTab = .dictionary
    var focusSearchToken: Int = 0
    var toast: ToastMessage?

    // Bookmarks (persisted, dictionary metadata only) & session history (in-memory only!)
    var pinnedItems: [PinnedItem] = []
    var historyItems: [HistoryItem] = []

    // Sub-states
    var search = SearchState()
    var browse = BrowseState()
    var coding = CodingState()
    var pendingOpenURLs: [URL] = []

    @ObservationIgnored private(set) var buildTask: Task<Void, Never>?
    @ObservationIgnored private var buildGeneration: UInt64 = 0
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var rootSheetTransitionTask: Task<Void, Never>?
    @ObservationIgnored private var recentExternalOpens: [URL: Date] = [:]
    @ObservationIgnored private var pendingMultiFileNotice: (loadedFilename: String, skippedCount: Int)?
    @ObservationIgnored private var didBootstrap = false

    var activeIdentity: DictionaryIdentity? { activeReader.map(DictionaryIdentity.init(reader:)) }
    var preferredColorScheme: ColorScheme? { appearance.colorScheme }
    var isCodingLocked: Bool {
        if isSwitchingRelease || activeReader == nil { return true }
        if coding.boundDictionary != nil, coding.boundDictionary != activeIdentity { return true }
        if case .versionLocked = coding.sessionStatus { return true }
        return false
    }

    var hasAnyOverlayOpen: Bool {
        activeRootSheet != nil || coding.showColumnMapper ||
        coding.recodeTarget != nil || quickRecodeTarget != nil || auditRecodeTarget != nil ||
        coding.showBatchAcceptSheet || coding.showBatchNoteSheet ||
        coding.showExportSummarySheet || coding.showClinicalExcelExportSheet || coding.showTermMatchInheritSheet ||
        coding.draftMismatch != nil || pendingGlobalConflict != nil ||
        showNewProjectSheet || editingProject != nil || showArchiveTempBatchSheet
    }

    init(prefsStore: PreferencesStore = PreferencesStore(), cache: URL? = nil, credentialResolver:CredentialResolver? = nil, decisionStore: DecisionStore? = nil) {
        self.prefsStore = prefsStore
        let envCache = ProcessInfo.processInfo.environment["MEDDRA_CACHE_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cache { self.cacheDirectory = cache }
        else if let envCache, !envCache.isEmpty {
            self.cacheDirectory = URL(fileURLWithPath: envCache, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = base.appendingPathComponent("MedDRABrowser", isDirectory: true)
        }
        self.projectStore = prefsStore.ephemeral ? ProjectStore(root:self.cacheDirectory.appending(path:"projects")) : ProjectStore()
        self.globalDecisionStore = decisionStore ?? (prefsStore.ephemeral
            ? DecisionStore(file: self.cacheDirectory.appendingPathComponent("decisions.json"))
            : DecisionStore())
        self.library = MedDRALibrary(cacheDirectory: self.cacheDirectory)

        let stored = prefsStore.load()
        var seenRoots = Set<String>()
        self.roots = stored.rootPaths.map { Self.canonicalRoot(URL(fileURLWithPath: $0, isDirectory: true)) }
            .filter { seenRoots.insert($0.path).inserted }
        self.appearance = stored.appearance
        self.language = stored.language
        self.inspectorWidth = min(max(stored.inspectorWidth, 300), 620)
        self.codingInspectorWidth = min(max(stored.codingInspectorWidth, 300), 480)
        self.browseSidebarWidth = min(max(stored.browseSidebarWidth, 220), 460)
        self.browse.gridViewMode = stored.browseGridViewMode
        self.showBrowseSidebar = stored.showBrowseSidebar
        self.showInspector = stored.showInspector
        self.coding.columnWidths = stored.codingColumnWidths
        self.pinnedItems = stored.pinnedItems
        self.historyItems = [] // Privacy hardening: never load free-text search history from disk.

        if let envApp = ProcessInfo.processInfo.environment["MEDDRA_APPEARANCE"],
           let parsed = AppAppearance(rawValue: envApp.lowercased()) {
            self.appearance = parsed
        }
        let allowRealInEphemeral = ProcessInfo.processInfo.environment["MEDDRA_ALLOW_REAL_CREDENTIAL_IN_EPHEMERAL"] == "1"
        resolver = credentialResolver ?? ((prefsStore.ephemeral && !allowRealInEphemeral) ? nil : CredentialResolver())
        endpointID = stored.endpointID
        #if INTERNAL_DGX
        dgxModelID = DGXModel.find(stored.modelID)?.id ?? LLMPreset.dgx.model
        #endif
        effortByModel = stored.effortByModel
        aiCustomURL = stored.customBaseURL
        aiCustomModel = stored.customModel
        #if INTERNAL_DGX
        fastTriagePreference = stored.enableFastTriage
        #endif
        aiEnabledExplicit = stored.aiEnabledExplicit
        aiEnabled = aiEnabledExplicit ?? (resolver?.resolve(endpointID,custom:aiCustomURL).available == true)
        restoringAI = false
        rebuildAIClient(persist:false)
        cleanupOwnTempDirectory()
        refreshCacheMetrics()
        self.coding.otherUnsavedEdits = { [weak self] in self?.hasUnsavedEdits == true }
        self.coding.onContextChanged = { [weak self] in
            self?.syncCodingInspector()
        }
    }

    private func cleanupOwnTempDirectory() {
        let tmpDir = cacheDirectory.appendingPathComponent("tmp", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: tmpDir.path),
              let entries = try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) else { return }
        for url in entries {
            try? fm.removeItem(at: url)
        }
    }

    // MARK: Root Sheet & Workspace Switching (single-entry .sheet(item:) + inspector sync)
    func openRootSheet(_ sheet: ActiveRootSheet, binTab: BinHistoryTab? = nil, settingsSection: SettingsSectionTab? = nil) {
        if sheet == .settings, activeReader != nil {
            if let settingsSection { self.settingsSection = settingsSection }
            activeRootSheet = nil
            switchWorkspace(to: .settings, animated: true)
            return
        }
        if sheet == .commandPalette && activeReader == nil { return }
        rootSheetTransitionTask?.cancel()
        if let binTab { binHistoryTab = binTab }
        if let settingsSection { self.settingsSection = settingsSection }
        if activeRootSheet == sheet { return }
        if activeRootSheet != nil {
            activeRootSheet = nil
            rootSheetTransitionTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(260))
                guard let self, !Task.isCancelled else { return }
                self.activeRootSheet = sheet
            }
        } else {
            activeRootSheet = sheet
        }
    }

    func closeAllSheets() {
        rootSheetTransitionTask?.cancel()
        activeRootSheet = nil
        coding.cancelColumnMapper()
        coding.recodeTarget = nil
        quickRecodeTarget = nil
        auditRecodeTarget = nil
        coding.showBatchAcceptSheet = false
        coding.showBatchNoteSheet = false
        coding.showExportSummarySheet = false
        coding.showClinicalExcelExportSheet = false
        coding.clinicalExcelExportReceipt = nil
        coding.showTermMatchInheritSheet = false
        coding.inheritConfirmScope = .allEligible
        coding.draftMismatch = nil
    }

    func setLookupSubTab(_ sub: LookupSubTab) {
        lookupSubTab = sub
        switch sub {
        case .search:
            break
        case .tree:
            browse.subMode = .tree
        case .smq:
            browse.subMode = .smq
            if let reader = activeReader, browse.smqHits.isEmpty {
                browse.reloadSMQList(reader: reader) { _ in
                    if self.activeTab == .search && self.lookupSubTab == .smq {
                        self.syncInspectorForActiveWorkspace()
                    }
                }
            }
        }
        syncInspectorForActiveWorkspace()
    }

    func switchWorkspace(to tab: WorkspaceTab, animated: Bool = false) {
        let apply = {
            self.activeTab = tab
            self.syncInspectorForActiveWorkspace()
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.14), apply)
        } else {
            apply()
        }
    }

    func syncInspectorForActiveWorkspace() {
        switch activeTab {
        case .search:
            switch lookupSubTab {
            case .search:
                switch search.activeSelection {
                case .hit(let termID):
                    if let term = search.displayedTerms.first(where: { $0.id == termID }) {
                        inspect(term: term, recordHistoryEntry: false)
                    } else {
                        inspectorSelection = nil
                    }
                case .compoundCandidate(let segIdx, let termID):
                    if let segs = search.response?.compoundAlert?.segments,
                       segs.indices.contains(segIdx),
                       let cand = segs[segIdx].candidates.first(where: { $0.term.id == termID }) {
                        inspect(term: cand.term, recordHistoryEntry: false)
                    } else {
                        inspectorSelection = nil
                    }
                case .smq(let code):
                    if let smq = search.response?.smqs.first(where: { $0.code == code }) {
                        inspect(smq: smq, recordHistoryEntry: false)
                    } else {
                        inspectorSelection = .smq(code)
                        inspectorReloadToken += 1
                    }
                case nil:
                    inspectorSelection = nil
                }
            case .tree:
                if let term = browse.selectedTreeTerm {
                    inspect(term: term, recordHistoryEntry: false)
                } else {
                    inspectorSelection = nil
                }
            case .smq:
                if let smq = browse.selectedSMQ {
                    inspect(smq: smq, recordHistoryEntry: false)
                } else {
                    inspectorSelection = nil
                }
            }
        case .coding:
            syncCodingInspector()
        case .quickCode, .audit, .decisions, .settings:
            break
        }
    }

    func syncCodingInspector() {
        guard activeTab == .coding else {
            coding.inspectorOwnerTermID = nil
            coding.inspectorIsExplicitCandidate = false
            return
        }
        if let model = coding.selectedModel, let code = coding.displayedRow(model.id)?.llt?.code, let llt = activeReader?.term(code:code,level:.llt) {
            coding.inspectorOwnerTermID = model.id
            coding.inspectorIsExplicitCandidate = false
            if inspectorSelection != .term(llt) {
                inspect(term: llt, recordHistoryEntry: false)
            }
        } else {
            inspectorSelection = nil
            coding.inspectorOwnerTermID = nil
            coding.inspectorIsExplicitCandidate = false
        }
    }

    func openCodingRowInspector(_ model: CodingRowDisplayModel) {
        guard coding.isVisible(model.id) else { return }
        coding.selectedTermID = model.id
        if let code = coding.displayedRow(model.id)?.llt?.code, let llt = activeReader?.term(code:code,level:.llt) {
            coding.inspectorOwnerTermID = model.id
            coding.inspectorIsExplicitCandidate = false
            inspect(term: llt)
            withAnimation(.easeOut(duration: 0.16)) { coding.showEmbeddedInspector = true }
            Task { await loadCodingRowDetail(id: model.id, lltCode: llt.code) }
        } else {
            syncCodingInspector()
        }
    }

    func toggleCodingLLTInspector(rowID: String) {
        guard coding.isVisible(rowID) else { return }
        if coding.showEmbeddedInspector && coding.inspectorOwnerTermID == rowID && !coding.inspectorIsExplicitCandidate {
            withAnimation(.easeOut(duration: 0.14)) { coding.showEmbeddedInspector = false }
            coding.inspectorOwnerTermID = nil
            coding.cancelDetail()
            return
        }
        coding.selectedTermID = rowID
        coding.inspectorOwnerTermID = rowID
        coding.inspectorIsExplicitCandidate = false
        let summaryRow = coding.displayedRow(rowID)
        if let lltCode = summaryRow?.llt?.code,
           let llt = activeReader?.term(code: lltCode, level: .llt) {
            inspect(term: llt)
        } else {
            inspectorSelection = nil
        }
        withAnimation(.easeOut(duration: 0.16)) { coding.showEmbeddedInspector = true }
        Task { await loadCodingRowDetail(id: rowID, lltCode: summaryRow?.llt?.code) }
    }

    func loadCodingRowDetail(id: String, lltCode: UInt32? = nil) async {
        guard let session = coding.session, !isCodingLocked, coding.selectedTermID == id,
              coding.inspectorOwnerTermID == id, coding.isVisible(id) else { return }
        coding.cancelDetail()
        let gen = coding.rowDetailGeneration
        coding.isLoadingRowDetail = true
        let position = coding.focusedKey(for:id)
        let sheet = coding.showUniqueTerms ? coding.uniqueSheetScope : coding.selectedSheetName
        let task = Task { try await session.detail(id:id,lltCode:lltCode,position:position,sheetName:sheet) }
        coding.detailTask = task
        let result = await task.result
        guard coding.rowDetailGeneration == gen else { return }
        coding.isLoadingRowDetail = false
        coding.detailTask = nil
        guard !task.isCancelled, coding.session === session, !isCodingLocked,
              coding.selectedTermID == id, coding.inspectorOwnerTermID == id, coding.isVisible(id) else { return }
        guard position == coding.focusedKey(for:id) else { return }
        coding.activeRowDetail = try? result.get()
    }

    func inspectCodingCompoundCandidate(_ term: MedDRATerm, forRowID rowID: String) {
        guard coding.isVisible(rowID) else { return }
        coding.selectedTermID = rowID
        coding.inspectorOwnerTermID = rowID
        coding.inspectorIsExplicitCandidate = true
        inspect(term: term)
        withAnimation(.easeOut(duration: 0.16)) { coding.showEmbeddedInspector = true }
    }

    func toggleCodingEmbeddedInspector() {
        withAnimation(.easeOut(duration: 0.16)) {
            coding.showEmbeddedInspector.toggle()
        }
        if coding.showEmbeddedInspector {
            syncCodingInspector()
        } else if coding.inspectorIsExplicitCandidate {
            coding.inspectorIsExplicitCandidate = false
            coding.inspectorOwnerTermID = nil
        }
    }

    func switchSearchMode(to mode: SearchMode) {
        search.mode = mode
        switch mode {
        case .clinical:
            if let hit = search.response?.hits.first(where: { $0.term.id == search.selectedTermID }) ?? search.response?.hits.first {
                search.selectHit(termID: hit.term.id)
            } else if let smq = search.response?.smqs.first {
                search.selectSMQ(code: smq.code)
            } else {
                search.activeSelection = nil
                search.selectedTermID = nil
            }
        case .advanced:
            if let hit = search.advancedHits.first(where: { $0.id == search.selectedTermID }) ?? search.advancedHits.first {
                search.selectHit(termID: hit.id)
            } else {
                search.activeSelection = nil
                search.selectedTermID = nil
            }
        }
        syncInspectorForActiveWorkspace()
    }

    func clearClinicalSearch() {
        search.cancel()
        search.searchGeneration &+= 1
        search.query = ""
        search.response = nil
        search.activeSelection = nil
        search.selectedTermID = nil
        search.isSearching = false
        search.clinicalElapsedMs = 0
        if activeTab == .search {
            inspectorSelection = nil
        }
    }

    func inspectTermSMQs(_ term: MedDRATerm) {
        guard term.level == .pt || term.level == .llt else { return }
        if activeTab == .coding {
            coding.inspectorOwnerTermID = (coding.selectedModel?.displayLLT?.id == term.id) ? coding.selectedModel?.id : nil
            coding.inspectorIsExplicitCandidate = false
        }
        inspect(term: term)
        if activeTab == .coding {
            withAnimation(.easeOut(duration: 0.16)) { coding.showEmbeddedInspector = true }
        } else {
            withAnimation(.easeOut(duration: 0.16)) { showInspector = true }
        }
        inspectorScrollRequest = ScrollRequest(targetID: "inspector.smqSection")
    }

    // MARK: Persistence (non-sensitive UI preferences & dictionary bookmarks only)
    func savePreferences() {
        var prefs = StoredPreferences(
            rootPaths: roots.map(Self.canonicalPath),
            lastSelectedVersion: selectedRelease?.version,
            appearance: appearance,
            language: language,
            inspectorWidth: inspectorWidth,
            codingInspectorWidth: codingInspectorWidth,
            browseSidebarWidth: browseSidebarWidth,
            browseGridViewMode: browse.gridViewMode,
            showBrowseSidebar: showBrowseSidebar,
            showInspector: showInspector,
            codingColumnWidths: coding.columnWidths,
            pinnedItems: pinnedItems,
            historyItems: [] // Never persist free-text search history.
        )
        #if INTERNAL_DGX
        prefs.enableFastTriage = fastTriagePreference
        #endif
        prefs.aiEnabledExplicit = aiEnabledExplicit
        prefs.endpointID = endpointID
        prefs.modelID = modelID
        prefs.effortByModel = effortByModel.filter {
            if $0.key == LLMPreset.cmsModel { return LLMPreset.cmsEfforts.contains($0.value) }
            #if INTERNAL_DGX
            if let model = DGXModel.find($0.key) { return model.efforts.contains($0.value) }
            #endif
            return LLMPreset.customEfforts.contains($0.value)
        }
        prefs.customBaseURL = EndpointID.custom.url(custom:aiCustomURL)?.absoluteString ?? ""
        prefs.customModel = aiCustomModel
        prefsStore.save(prefs)
    }

    func setAppearance(_ next: AppAppearance) {
        withAnimation(.easeInOut(duration: 0.18)) {
            appearance = next
        }
        applyNSAppearance(next)
        savePreferences()
    }

    func toggleLightDarkAppearance(currentResolvedScheme: ColorScheme) {
        let next: AppAppearance
        switch appearance {
        case .light: next = .dark
        case .dark: next = .light
        case .system: next = currentResolvedScheme == .dark ? .light : .dark
        }
        setAppearance(next)
    }

    func applyNSAppearance(_ next: AppAppearance) {
        let nsAppearance: NSAppearance? = {
            switch next {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
            }
        }()
        NSApp.appearance = nsAppearance
        for win in NSApp.windows {
            win.appearance = nsAppearance
        }
    }

    // MARK: Toast Feedback
    func showToast(_ message: String, severity: SeverityLevel = .ok, duration: Double = 2.4) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            toast = ToastMessage(message: message, severity: severity)
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.22)) {
                    self.toast = nil
                }
            }
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        toast = nil
    }

    func copyToPasteboard(_ text: String, toastMessage: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(toastMessage ?? "已复制：\(text)", severity: .ok)
    }

    func copyActiveCode() {
        if activeTab == .coding {
            guard let model = coding.selectedModel else { return }
            if let code = coding.displayedRow(model.id)?.llt?.code {
                copyToPasteboard(String(code), toastMessage: "已复制 LLT 代码 \(String(code))")
                return
            }
            if coding.showEmbeddedInspector,
               coding.inspectorIsExplicitCandidate,
               coding.inspectorOwnerTermID == model.id,
               let selection = inspectorSelection {
                switch selection {
                case .term(let term):
                    copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
                case .smq(let code):
                    copyToPasteboard(String(code), toastMessage: "已复制 SMQ 代码 \(String(code))")
                }
                return
            }
            if model.isCompound {
                showToast("当前复合行无默认单码，请先点选拆分子项或人工改码", severity: .p2)
            }
            return
        }
        if let selection = inspectorSelection {
            switch selection {
            case .term(let term):
                copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
            case .smq(let code):
                copyToPasteboard(String(code), toastMessage: "已复制 SMQ 代码 \(String(code))")
            }
        }
    }

    // MARK: Bookmarks (dictionary metadata only) & Session History (in-memory only)
    func isPinned(_ term: MedDRATerm) -> Bool {
        pinnedItems.contains(where: { $0.id == "term:\(term.id)" })
    }

    func isPinned(smqCode: UInt32) -> Bool {
        pinnedItems.contains(where: { $0.id == "smq:\(smqCode)" })
    }

    func togglePin(_ term: MedDRATerm) {
        let key = "term:\(term.id)"
        if let idx = pinnedItems.firstIndex(where: { $0.id == key }) {
            pinnedItems.remove(at: idx)
            showToast("已从收藏夹移除 \(term.code)", severity: .p3)
        } else {
            pinnedItems.insert(PinnedItem(term: term), at: 0)
            showToast("已收藏 \(term.level.shortCode) \(term.code)", severity: .ok)
        }
        savePreferences()
    }

    func togglePin(_ smq: SMQ) {
        let key = "smq:\(smq.code)"
        if let idx = pinnedItems.firstIndex(where: { $0.id == key }) {
            pinnedItems.remove(at: idx)
            showToast("已从收藏夹移除 SMQ \(smq.code)", severity: .p3)
        } else {
            pinnedItems.insert(PinnedItem(smq: smq), at: 0)
            showToast("已收藏 SMQ \(smq.code)", severity: .ok)
        }
        savePreferences()
    }

    func updatePinnedGroup(id: String, tag: String?) {
        guard let idx = pinnedItems.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = tag?.trimmingCharacters(in: .whitespacesAndNewlines)
        pinnedItems[idx].groupTag = (trimmed?.isEmpty == true) ? nil : trimmed
        savePreferences()
    }

    func removePinned(id: String) {
        pinnedItems.removeAll(where: { $0.id == id })
        savePreferences()
    }

    func clearPinned() {
        pinnedItems.removeAll()
        savePreferences()
    }

    func recordHistory(
        kind: HistoryItem.Kind,
        title: String,
        subtitle: String,
        code: UInt32? = nil,
        levelRaw: UInt32? = nil,
        advancedPayload: AdvancedSearchPayload? = nil
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        if historyItems.first?.kind == kind &&
            historyItems.first?.title == cleanTitle &&
            historyItems.first?.code == code &&
            historyItems.first?.advancedPayload == advancedPayload {
            return
        }
        historyItems.insert(
            HistoryItem(kind: kind, title: cleanTitle, subtitle: subtitle, code: code, levelRaw: levelRaw, advancedPayload: advancedPayload),
            at: 0
        )
        if historyItems.count > 100 {
            historyItems = Array(historyItems.prefix(100))
        }
    }

    func clearHistory() {
        historyItems.removeAll()
    }

    // MARK: Inspection & Unified Navigation State Machine
    func inspect(term: MedDRATerm, recordHistoryEntry: Bool = true) {
        inspectorSelection = .term(term)
        inspectorReloadToken += 1
        if recordHistoryEntry {
            recordHistory(kind: .term, title: term.displayPrimary(language: language), subtitle: "\(term.level.shortCode) · \(term.code)", code: term.code, levelRaw: term.level.rawValue)
        }
    }

    func inspect(smq: SMQ, recordHistoryEntry: Bool = true) {
        inspectorSelection = .smq(smq.code)
        inspectorReloadToken += 1
        if recordHistoryEntry {
            recordHistory(kind: .smq, title: smq.displayPrimary(language: language), subtitle: "SMQ · \(smq.code)", code: smq.code)
        }
    }

    func captureCurrentContext() -> NavigationContext {
        let label: String
        switch activeTab {
        case .search:
            switch lookupSubTab {
            case .search:
                let q = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
                label = q.isEmpty ? "返回查阅" : "返回检索（\(String(q.prefix(12)))）"
            case .tree:
                if let t = browse.selectedTreeTerm {
                    label = "返回 \(t.level.shortCode) \(t.codeText)"
                } else {
                    label = "返回 5 级树"
                }
            case .smq:
                if let smq = browse.selectedSMQ {
                    label = "返回 SMQ \(smq.codeText)"
                } else {
                    label = "返回 SMQ"
                }
            }
        case .coding:
            if let domain = coding.codingTypeFilter {
                label = "返回项目工作台（\(domain.shortBadge)）"
            } else {
                label = "返回项目工作台"
            }
        case .quickCode:
            label = "返回快捷编码"
        case .audit:
            label = "返回项目工作台"
        case .decisions:
            label = "返回决策库"
        case .settings:
            label = "返回设置"
        }
        return NavigationContext(
            tab: activeTab,
            lookupSubTab: lookupSubTab,
            labelZh: label,
            searchQuery: search.query,
            searchSelection: search.activeSelection,
            codingTermID: coding.selectedTermID,
            codingDomainFilter: coding.codingTypeFilter,
            codingScrollRowID: coding.selectedTermID,
            browseSubMode: browse.subMode,
            treePathKey: browse.selectedTreePathKey,
            selectedTreeTerm: browse.selectedTreeTerm,
            activePathContext: browse.activePathContext,
            smqCode: browse.selectedSMQ?.code,
            inspectorSelection: inspectorSelection
        )
    }

    private func pushBackContext() {
        let ctx = captureCurrentContext()
        if let last = navigationBackStack.last,
           last.tab == ctx.tab,
           last.lookupSubTab == ctx.lookupSubTab,
           last.browseSubMode == ctx.browseSubMode,
           last.treePathKey == ctx.treePathKey,
           last.smqCode == ctx.smqCode,
           last.inspectorSelection == ctx.inspectorSelection {
            return
        }
        navigationBackStack.append(ctx)
        if navigationBackStack.count > 30 {
            navigationBackStack.removeFirst(navigationBackStack.count - 30)
        }
        navigationForwardStack.removeAll()
    }

    func navigate(to target: NavigationTarget, from source: NavigationSource) {
        guard let reader = activeReader else { return }
        if case .smq(let code) = target,
           activeTab == .search && lookupSubTab == .smq && browse.selectedSMQ?.code == code {
            return
        }
        if source != .browseTree {
            pushBackContext()
        }
        switch target {
        case .term(let term, let preferredPath):
            activeTab = .search
            lookupSubTab = .tree
            browse.subMode = .tree
            showInspector = true
            browse.revealInTree(term: term, preferredPath: preferredPath, reader: reader) { [weak self] msg in
                self?.showToast(msg, severity: .p3)
            }
            inspect(term: term)
        case .smq(let code):
            let origin: MedDRATerm? = {
                if case .term(let t) = inspectorSelection { return t }
                return nil
            }()
            activeTab = .search
            lookupSubTab = .smq
            browse.subMode = .smq
            showInspector = true
            browse.revealSMQ(code: code, reader: reader, originTerm: origin) { [weak self] msg in
                self?.showToast(msg, severity: .p3)
            }
            if let smq = reader.smq(code: code, includeNonCurrent: browse.includeNonCurrent) ?? reader.smq(code: code, includeNonCurrent: true) {
                inspect(smq: smq)
            } else {
                inspectorSelection = .smq(code)
                inspectorReloadToken += 1
            }
        }
    }

    func navigateBack() {
        if activeTab == .coding, coding.drilldownReturnState != nil {
            coding.returnToUniqueViewFromDrilldown()
            return
        }
        guard let target = navigationBackStack.popLast() else { return }
        navigationForwardStack.append(captureCurrentContext())
        restoreContext(target)
    }

    func navigateForward() {
        guard let target = navigationForwardStack.popLast() else { return }
        navigationBackStack.append(captureCurrentContext())
        restoreContext(target)
    }

    private func restoreContext(_ ctx: NavigationContext) {
        guard let reader = activeReader else { return }
        activeTab = ctx.tab
        lookupSubTab = ctx.lookupSubTab
        switch ctx.tab {
        case .search:
            browse.subMode = ctx.browseSubMode
            if ctx.lookupSubTab == .smq, let code = ctx.smqCode {
                browse.revealSMQ(code: code, reader: reader)
            } else if ctx.lookupSubTab == .tree {
                let parsedChain = Self.resolveTreeChain(from: ctx.treePathKey, reader: reader)
                if let targetTerm = parsedChain.last ?? ctx.selectedTreeTerm {
                    let matchingPath: HierarchyPath? = {
                        if let saved = ctx.activePathContext,
                           saved.chain(upTo: targetTerm.level).map(\.id) == parsedChain.map(\.id) {
                            return saved
                        }
                        guard !parsedChain.isEmpty else { return ctx.activePathContext }
                        return reader.pathsPage(for: targetTerm, offset: 0, limit: 200).items.first {
                            $0.chain(upTo: targetTerm.level).map(\.id) == parsedChain.map(\.id)
                        }
                    }()
                    browse.revealInTree(term: targetTerm, preferredPath: matchingPath, reader: reader)
                } else if case .term(let term)? = ctx.inspectorSelection {
                    browse.revealInTree(term: term, reader: reader)
                }
            } else {
                if let q = ctx.searchQuery, q != search.query {
                    search.query = q
                    Task { await performSearchImmediate(query: q) }
                }
                search.activeSelection = ctx.searchSelection
                search.selectedTermID = ctx.searchSelection?.hitTermID
            }
            if let sel = ctx.inspectorSelection {
                inspectorSelection = sel
                inspectorReloadToken += 1
            }
        case .coding:
            if ctx.codingDomainFilter != coding.codingTypeFilter {
                coding.selectDomain(ctx.codingDomainFilter)
            }
            if let id = ctx.codingTermID, coding.isVisible(id) {
                coding.selectedTermID = id
                coding.pendingScrollRowID = ctx.codingScrollRowID ?? id
                coding.scrollRequest = ScrollRequest(targetID: "coding:\(id)")
            }
            syncCodingInspector()
        case .quickCode, .audit, .decisions, .settings:
            break
        }
    }

    private static func resolveTreeChain(from pathKey: String?, reader: Mdx2Reader) -> [MedDRATerm] {
        guard let pathKey, !pathKey.isEmpty else { return [] }
        var chain: [MedDRATerm] = []
        for part in pathKey.split(separator: "/") {
            let comps = part.split(separator: ":", maxSplits: 1)
            guard comps.count == 2, let code = UInt32(comps[1]) else { continue }
            let level: TermLevel?
            switch comps[0].lowercased() {
            case "soc": level = .soc
            case "hlgt": level = .hlgt
            case "hlt": level = .hlt
            case "pt": level = .pt
            case "llt": level = .llt
            default: level = nil
            }
            if let level, let term = reader.term(code: code, level: level) {
                chain.append(term)
            }
        }
        return chain
    }

    func openTermInBrowse(_ term: MedDRATerm, preferredPath: HierarchyPath? = nil) {
        navigate(to: .term(term, preferredPath: preferredPath), from: .locateInTree)
    }

    func openSMQInBrowse(code: UInt32) {
        navigate(to: .smq(code), from: .inspectorSMQ)
    }

    func bringTermIntoRecode(_ term: MedDRATerm) {
        guard !isCodingLocked else {
            showToast("词典版本与导入时不一致，请先切回原版本", severity: .p0)
            return
        }
        guard coding.hasActiveSession, let model = coding.selectedModel, term.level == .llt, term.current else {
            showToast("请先在项目工作台中选中一条待处理记录，且仅可带入当前有效 LLT", severity: .p2)
            return
        }
        coding.recodeTarget = RecodeTarget(
            termID: model.id,
            rawTerm: model.rawTerm,
            codingType: model.codingType,
            decision: model.decision,
            suggestion: model.suggestion,
            preselectedLLT: term,
            defaultNotePrefix: nil
        )
        activeTab = .coding
    }

    // MARK: Bootstrap & Environment Hooks
    func bootstrapIfNeeded() {
        guard !didBootstrap else { return }
        didBootstrap = true

        let env = ProcessInfo.processInfo.environment
        if let envRoot = env["MEDDRA_SOURCE_ROOT"], !envRoot.isEmpty {
            let url = URL(fileURLWithPath: envRoot, isDirectory: true)
            if !roots.contains(where: { Self.canonicalPath($0) == Self.canonicalPath(url) }) {
                roots.insert(Self.canonicalRoot(url), at: 0)
            }
            Task {
                try? await refreshProjects()
                await scan(.startup(env["MEDDRA_INITIAL_VERSION"]))
                await buildTask?.value
                await applyEnvironmentScenario(env)
                if env["MEDDRA_SMOKE_TEST"] == "1", let reader = activeReader {
                    print("MEDDRA_SMOKE_READY version=\(reader.dictionaryVersion) terms=\(reader.count) hits=\(SearchEngine(reader: reader).search("xmz").hits.count)")
                    fflush(stdout)
                }
            }
            return
        }

        Task {
            try? await refreshProjects()
            if !roots.isEmpty || !prefsStore.ephemeral {
                let preferred = prefsStore.load().lastSelectedVersion
                await scan(.startup(preferred))
            }
        }
        return
    }

    private func applyEnvironmentScenario(_ env: [String: String]) async {
        guard let reader = activeReader else { return }
        if let tab = env["MEDDRA_INITIAL_TAB"].flatMap(WorkspaceTab.init(rawValue:)) {
            activeTab = tab
        }
        if let query = env["MEDDRA_INITIAL_QUERY"], !query.isEmpty {
            search.query = query
            await performSearchImmediate(query: query)
            if let first = search.response?.hits.first?.term {
                search.selectHit(termID: first.id)
                inspect(term: first, recordHistoryEntry: false)
            }
        }
        if let mode = env["MEDDRA_INITIAL_BROWSE_MODE"].flatMap(BrowseSubMode.init(rawValue:)) {
            browse.subMode = mode
        }
        if env["MEDDRA_INITIAL_EXPAND_FIRST_SOC"] == "1", let firstSOC = browse.roots.first {
            browse.revealInTree(term: firstSOC, reader: reader)
            inspect(term: firstSOC, recordHistoryEntry: false)
        }
        if let smqQ = env["MEDDRA_INITIAL_SMQ_QUERY"], !smqQ.isEmpty {
            browse.smqQuery = smqQ
            browse.reloadSMQList(reader: reader)
            try? await Task.sleep(for: .milliseconds(300))
            if let target = browse.smqList.first {
                browse.selectSMQ(target, reader: reader)
                inspect(smq: target, recordHistoryEntry: false)
            }
        }
        if let listingPath = env["MEDDRA_INITIAL_LISTING"], !listingPath.isEmpty {
            let url = URL(fileURLWithPath: listingPath)
            if env["MEDDRA_INITIAL_TAB"] == nil {
                activeTab = .coding
            }
            await importListing(url: url, openMapperIfNeeded: false, autoExtractDemo: true)
            if coding.session != nil {
                await runBatchSuggestions()
                if env["MEDDRA_DEMO_CODING_STATES"] == "1" {
                    await applyDemoCodingStates()
                }
            }
        }
    }

    private func applyDemoCodingStates() async {
        guard !isCodingLocked, let session = coding.session, let reader = activeReader else { return }
        _ = try? await session.acceptExactMatches()
        await coding.refreshFromSession(reader: reader, currentIdentity: { [weak self] in self?.activeIdentity })
        let models = coding.allCachedModels()
        if let mod = models.first(where: { !$0.isCompound && $0.isEligibleForExact == false && $0.topHit?.term.current == true }),
           let hit = mod.topHit {
            _ = try? await session.applyDecision(
                termID: mod.id,
                input: DecisionInput(state: .modified, lltCode: hit.term.code, ptCode: hit.term.parentPT, note: "经临床医学核对口语表述，确认编码至此 LLT。")
            )
        }
        if let compoundModel = models.first(where: \.isCompound) {
            _ = try? await session.applyDecision(
                termID: compoundModel.id,
                input: DecisionInput(state: .querySplit, note: "按 MedDRA PTC 建议向研究者发起质疑并拆分记录。")
            )
            coding.selectedTermID = compoundModel.id
        }
        await coding.refreshFromSession(reader: reader, currentIdentity: { [weak self] in self?.activeIdentity })
    }

    // MARK: Dictionary Discovery & Selection
    func chooseDictionaryFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.title = "选择本地 MedDRA 词典文件夹（只读）"
        panel.message = "可选择单个语言目录或包含多版本/中英文的上级目录。应用不会向词典目录写入任何文件。"
        panel.prompt = "选择文件夹"
        if panel.runModal() == .OK {
            addRoots(panel.urls)
        }
    }

    private static func canonicalPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func canonicalRoot(_ url: URL) -> URL {
        URL(fileURLWithPath: canonicalPath(url), isDirectory: true)
    }

    func addRoots(_ urls: [URL]) {
        var added = false
        let canonical = urls.map(Self.canonicalRoot)
        for std in canonical {
            if !roots.contains(where: { Self.canonicalPath($0) == std.path }) {
                roots.append(std)
                added = true
            }
        }
        if added { savePreferences() }
        scheduleScan(.adding(canonical))
    }

    func removeRoot(_ url: URL) {
        roots.removeAll(where: { Self.canonicalPath($0) == Self.canonicalPath(url) })
        savePreferences()
        scheduleScan(.refresh)
    }

    private func deactivateActiveDictionary() {
        cancelBuild()
        cancelDictionaryWork()
        quick = nil; closeCurrentAuditSession()
        coding.cancelColumnMapper()
        coding.cancelSuggestion()
        coding.cancelBaselineComparison()
        search.cancel()
        search.searchGeneration &+= 1
        activeReader = nil
        searchEngine = nil
        selectedRelease = nil
        pendingRelease = nil
        search.response = nil
        search.advancedHits = []
        search.socChoices = []
        search.activeSelection = nil
        search.selectedTermID = nil
        browse.roots = []
        browse.flattenedRows = []
        browse.gridPage = nil
        browse.smqHits = []
        browse.selectedSMQ = nil
        browse.smqMembersPage = nil
        inspectorSelection = nil
        navigationBackStack.removeAll()
        navigationForwardStack.removeAll()
    }

    private func scheduleScan(_ intent:ScanIntent) {
        cancelBuild()
        let ticket = scanGeneration
        scanTask = Task { [weak self] in
            guard let self, !Task.isCancelled, ticket == self.scanGeneration else { return }
            await self.scan(intent)
        }
    }

    func scanRoots(autoSelectPreferredVersion: String? = nil) async {
        await scan(autoSelectPreferredVersion.map { .startup($0) } ?? .refresh)
    }

    private func scan(_ intent: ScanIntent) async {
        scanGeneration &+= 1
        let ticket = scanGeneration
        let old = releases
        defer { if ticket == scanGeneration { isScanning = false } }
        let shared = prefsStore.ephemeral ? [] : DictionaryDiscovery.sharedRoots
        isScanning = true
        let rootsCopy = roots
        let result = await Task.detached(priority: .userInitiated) {
            try? DictionaryDiscovery.scanWithFallback(roots: rootsCopy, fallback: shared)
        }.value
        guard ticket == scanGeneration, !Task.isCancelled else { return }
        isScanning = false
        guard let result else {
            discoveryWarnings = ["扫描目录时发生错误，请检查文件夹读取权限。"]
            return
        }
        releases = result.releases
        discoveryWarnings = result.warnings
        if result.limitReached {
            discoveryWarnings.append("目录扫描达到上限（4,000 个目录），建议直接选择更具体的 MedDRA 文件夹。")
        }

        let fallback = releases.first(where: \.isBilingual) ?? releases.first
        var target:MedDRARelease?
        switch intent {
        case .startup(let preferred):
            target = releases.first { $0.version == preferred } ?? fallback
        case .refresh:
            target = releases.first { $0.version == selectedRelease?.version } ?? fallback
        case .adding(let urls):
            for url in urls {
                target = releases.first { candidate in
                    candidate.directories.values.contains { Self.canonicalRoot($0).pathComponents.starts(with: url.pathComponents) } &&
                    !old.contains { $0.version == candidate.version && $0.sourceSignature == candidate.sourceSignature }
                }
                if target != nil { break }
            }
            guard target != nil else { return }
        }
        guard let target else { deactivateActiveDictionary(); return }
        if activeIdentity?.version == target.version && activeIdentity?.sourceSignature == target.sourceSignature {
            selectedRelease = target
            return
        }
        selectRelease(target)
    }

    func selectRelease(_ release: MedDRARelease, force:Bool = false) {
        cancelBuild()
        if !force && activeIdentity?.version == release.version && activeIdentity?.sourceSignature == release.sourceSignature { return }
        cancelDictionaryWork()
        buildTask?.cancel()
        buildGeneration &+= 1
        let gen = buildGeneration
        search.cancel()
        coding.cancelSuggestion()
        coding.cancelBaselineComparison()
        coding.cancelColumnMapper()
        buildError = nil
        pendingRelease = release
        isBuildingIndex = activeReader == nil
        buildProgress = UIBuildProgress(stage: "正在校验词典来源…", fraction: 0.05)

        buildTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reader = try await self.library.release(release) { [weak self] progress in
                    let friendlyStage = Self.humanizeBuildStage(progress.stage)
                    Task { @MainActor in
                        guard self?.buildGeneration == gen else { return }
                        self?.buildProgress = UIBuildProgress(stage: friendlyStage, fraction: progress.fraction)
                    }
                }
                guard !Task.isCancelled, self.buildGeneration == gen else { return }
                await self.finishActivating(release: release, reader: reader, generation: gen)
            } catch is CancellationError {
                await MainActor.run {
                    guard self.buildGeneration == gen else { return }
                    self.pendingRelease = nil
                    self.isBuildingIndex = false
                    self.buildProgress = nil
                    self.showToast("已取消构建索引", severity: .p2)
                }
            } catch {
                await MainActor.run {
                    guard self.buildGeneration == gen else { return }
                    self.pendingRelease = nil
                    self.isBuildingIndex = false
                    self.buildProgress = nil
                    self.buildError = self.friendlyCoreError(error)
                    self.showToast("索引构建失败", severity: .p0)
                }
            }
        }
    }

    func cancelBuild() {
        scanGeneration &+= 1
        isScanning = false
        buildTask?.cancel()
        buildGeneration &+= 1
        buildTask = nil
        pendingRelease = nil
        isBuildingIndex = false
        buildProgress = nil
    }

    private func finishActivating(release: MedDRARelease, reader: Mdx2Reader, generation: UInt64) async {
        guard buildGeneration == generation else { return }
        quick = nil; closeCurrentAuditSession()
        selectedRelease = release
        pendingRelease = nil
        activeReader = reader
        searchEngine = SearchEngine(reader: reader)
        isBuildingIndex = false
        buildProgress = nil
        buildError = nil

        navigationBackStack.removeAll()
        navigationForwardStack.removeAll()
        search.resetForDictionaryChange(reader: reader)
        browse.resetForDictionaryChange(reader: reader)
        inspectorSelection = nil
        inspectorReloadToken += 1

        if let session = coding.session {
            await session.updateActiveDictionary(reader)
            let status = await session.status
            guard buildGeneration == generation, coding.session === session else { return }
            coding.sessionStatus = status
            if status == .ready {
                await coding.refreshFromSession(reader: reader, currentIdentity: { [weak self] in self?.activeIdentity })
            }
            guard buildGeneration == generation else { return }
        }

        let versions = await library.cachedVersions
        guard buildGeneration == generation else { return }
        cachedVersions = versions
        refreshCacheMetrics()
        savePreferences()

        if !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await performSearchImmediate(query: search.query)
        }
        guard buildGeneration == generation else { return }
        highlightedReleaseSignature = release.sourceSignature
        showToast("已载入 MedDRA \(release.version)（\(release.languageDisplayLabel)）", severity: .ok)

        if !pendingOpenURLs.isEmpty {
            let queued = pendingOpenURLs
            pendingOpenURLs.removeAll()
            openExternalURLBatch(queued)
        }
    }

    private nonisolated static func humanizeBuildStage(_ raw: String) -> String {
        var text = raw
        if text.hasPrefix("读取 zh ") {
            text = "正在读取中文 " + text.dropFirst("读取 zh ".count) + " 术语表"
        } else if text.hasPrefix("读取 en ") {
            text = "正在读取英文 " + text.dropFirst("读取 en ".count) + " 术语表"
        } else {
            text = text.replacingOccurrences(of: " zh ", with: " 中文 ")
                .replacingOccurrences(of: " en ", with: " 英文 ")
        }
        return text
    }

    func clearMemoryCache() {
        Task {
            await library.clearMemoryCache()
            cachedVersions = await library.cachedVersions
            showToast("已清理本地词典内存缓存", severity: .ok)
        }
    }

    func rebuildCurrentIndex() {
        guard let release = selectedRelease else { return }
        let suffix = "-\(release.version)-\(release.sourceSignature).mdx2"
        if let files = try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
            for f in files where f.lastPathComponent.hasSuffix(suffix) {
                try? FileManager.default.removeItem(at: f)
            }
        }
        Task {
            await library.clearMemoryCache()
            refreshCacheMetrics()
            selectRelease(release, force:true)
        }
    }

    func clearDiskCache() {
        Task {
            await library.clearMemoryCache()
            let fm = FileManager.default
            if let files = try? fm.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
                for f in files where f.pathExtension.lowercased() == "mdx2" {
                    try? fm.removeItem(at: f)
                }
            }
            cachedVersions = await library.cachedVersions
            refreshCacheMetrics()
            showToast("已清空本地词典磁盘缓存", severity: .ok)
        }
    }

    func refreshCacheMetrics() {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey]) else {
            cacheDiskBytes = 0
            return
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        cacheDiskBytes = total
    }

    // MARK: Search Execution (generation + DictionaryIdentity guarded)
    func scheduleClinicalSearch() {
        search.cancel()
        search.searchGeneration &+= 1
        let trimmed = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            search.response = nil
            search.activeSelection = nil
            search.selectedTermID = nil
            search.isSearching = false
            search.clinicalElapsedMs = 0
            if activeTab == .search {
                inspectorSelection = nil
            }
            return
        }
        search.searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await self.performSearchImmediate(query: trimmed, explicitSubmit: false)
        }
    }

    func performSearchImmediate(query: String, explicitSubmit: Bool = false) async {
        guard let engine = searchEngine, let expectedIdentity = activeIdentity else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            search.response = nil
            if activeTab == .search {
                inspectorSelection = nil
            }
            return
        }
        search.searchGeneration &+= 1
        let gen = search.searchGeneration
        let opts = search.options
        search.isSearching = true
        let start = CFAbsoluteTimeGetCurrent()
        let resp = await Task.detached(priority: .userInitiated) {
            engine.search(trimmed, options: opts)
        }.value
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        guard !Task.isCancelled, search.searchGeneration == gen, activeIdentity == expectedIdentity else { return }
        search.response = resp
        search.clinicalElapsedMs = ms
        search.isSearching = false
        let isClinicalSearchVisible = (activeTab == .search && search.mode == .clinical)

        if trimmed.count == 8, trimmed.allSatisfy(\.isNumber),
           let exact = resp.hits.first(where: { $0.term.codeText == trimmed }) {
            search.selectHit(termID: exact.term.id)
            if isClinicalSearchVisible {
                inspect(term: exact.term)
            }
        } else if isClinicalSearchVisible,
                  case .term(let current)? = inspectorSelection,
                  resp.hits.contains(where: { $0.term.id == current.id }) {
            // Preserve user's active inspector term (and its path filter / scroll) during live typing.
            search.selectHit(termID: current.id)
        } else if let first = resp.hits.first {
            if explicitSubmit || search.selectedTermID == nil || !resp.hits.contains(where: { $0.term.id == search.selectedTermID }) {
                search.selectHit(termID: first.term.id)
                if isClinicalSearchVisible {
                    inspect(term: first.term, recordHistoryEntry: false)
                }
            }
        } else if let firstSMQ = resp.smqs.first {
            search.selectSMQ(code: firstSMQ.code)
            if isClinicalSearchVisible {
                inspect(smq: firstSMQ, recordHistoryEntry: false)
            }
        } else {
            search.activeSelection = nil
            search.selectedTermID = nil
            if isClinicalSearchVisible {
                inspectorSelection = nil
            }
        }
        if trimmed.count >= 2 {
            recordHistory(kind: .search, title: trimmed, subtitle: "临床检索 · \(resp.hits.count) 条")
        }
    }

    func runAdvancedSearch() {
        search.cancel()
        guard let engine = searchEngine, let expectedIdentity = activeIdentity else { return }
        let firstText = search.advFirstText.trimmingCharacters(in: .whitespacesAndNewlines)
        let secondText = search.advSecondText.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = SearchCondition(firstText, operation: search.advFirstOp)
        let second = SearchCondition(secondText, operation: search.advSecondOp)
        guard !first.text.isEmpty || !second.text.isEmpty else {
            search.advancedElapsedMs = 0
            showToast("请至少输入一个检索条件", severity: .p2)
            return
        }
        search.searchGeneration &+= 1
        let gen = search.searchGeneration
        let boolOp = search.advBoolOp
        let firstOp = search.advFirstOp
        let secondOp = search.advSecondOp
        let opts = search.options
        search.isSearching = true
        let start = CFAbsoluteTimeGetCurrent()
        search.searchTask = Task {
            let terms = await Task.detached(priority: .userInitiated) {
                engine.advanced(first, second, operation: boolOp, options: opts)
            }.value
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            guard !Task.isCancelled, self.search.searchGeneration == gen, self.activeIdentity == expectedIdentity else { return }
            self.search.advancedHits = terms
            self.search.hasExecutedAdvancedSearch = true
            self.search.advancedElapsedMs = ms
            self.search.isSearching = false
            let isAdvancedVisible = (self.activeTab == .search && self.search.mode == .advanced)
            if let firstTerm = terms.first {
                self.search.selectHit(termID: firstTerm.id)
                if isAdvancedVisible {
                    self.inspect(term: firstTerm, recordHistoryEntry: false)
                }
            } else {
                self.search.activeSelection = nil
                self.search.selectedTermID = nil
                if isAdvancedVisible {
                    self.inspectorSelection = nil
                }
            }
            let payload = AdvancedSearchPayload(
                firstText: firstText,
                firstOp: firstOp,
                boolOp: boolOp,
                secondText: secondText,
                secondOp: secondOp
            )
            let historyTitle: String
            if !firstText.isEmpty && !secondText.isEmpty {
                historyTitle = "\(firstText) \(boolOp.shortZh) \(secondText)"
            } else {
                historyTitle = firstText.isEmpty ? secondText : firstText
            }
            self.recordHistory(kind: .search, title: historyTitle, subtitle: "高级搜索 · \(terms.count) 条", advancedPayload: payload)
        }
    }

    func rerunActiveSearch() {
        switch search.mode {
        case .clinical: scheduleClinicalSearch()
        case .advanced:
            if !search.advFirstText.isEmpty || !search.advSecondText.isEmpty {
                runAdvancedSearch()
            }
        }
    }

    // MARK: Keyboard Navigation Across All Workspaces
    func moveSelection(delta: Int) {
        guard let reader = activeReader else { return }
        switch activeTab {
        case .search:
            if lookupSubTab == .search {
                let list = search.displayedTerms
                guard !list.isEmpty else { return }
                let currentIdx = list.firstIndex(where: { $0.id == search.selectedTermID }) ?? (delta > 0 ? -1 : 0)
                let nextIdx = min(max(0, currentIdx + delta), list.count - 1)
                let term = list[nextIdx]
                search.selectHit(termID: term.id, scroll: true)
                inspect(term: term, recordHistoryEntry: false)
            } else if lookupSubTab == .tree {
                let selectable = browse.flattenedRows.filter { $0.term != nil }
                guard !selectable.isEmpty else { return }
                let currentIdx = selectable.firstIndex(where: { $0.id == browse.selectedTreePathKey }) ?? (delta > 0 ? -1 : 0)
                let nextIdx = min(max(0, currentIdx + delta), selectable.count - 1)
                let row = selectable[nextIdx]
                if let term = row.term {
                    browse.selectTreeRow(chain: row.chain, reader: reader)
                    browse.treeScrollRequest = ScrollRequest(targetID: row.id, flash: false)
                    inspect(term: term, recordHistoryEntry: false)
                }
            } else {
                let list = browse.smqList
                guard !list.isEmpty else { return }
                let currentIdx = list.firstIndex(where: { $0.code == browse.selectedSMQ?.code }) ?? (delta > 0 ? -1 : 0)
                let nextIdx = min(max(0, currentIdx + delta), list.count - 1)
                let smq = list[nextIdx]
                browse.selectSMQ(smq, reader: reader, scroll: false)
                browse.smqScrollRequest = ScrollRequest(targetID: "smq:\(smq.code)", flash: false)
                inspect(smq: smq, recordHistoryEntry: false)
            }

        case .coding:
            let rows = coding.filteredRowSummaries()
            guard !rows.isEmpty else { return }
            let currentIdx = rows.firstIndex(where: { $0.id == coding.selectedTermID }) ?? (delta > 0 ? -1 : 0)
            let nextIdx = min(max(0, currentIdx + delta), rows.count - 1)
            let row = rows[nextIdx]
            coding.selectedTermID = row.id
            coding.pendingScrollRowID = row.id
            coding.scrollRequest = ScrollRequest(targetID: "coding:\(row.id)")
            if coding.showEmbeddedInspector {
                coding.inspectorOwnerTermID = row.id
                Task { await loadCodingRowDetail(id: row.id, lltCode: row.llt?.code) }
            }
            syncCodingInspector()

        case .quickCode, .audit, .decisions, .settings:
            break
        }
    }

    func handleBrowseArrowHorizontal(expand: Bool) {
        guard activeTab == .search, lookupSubTab == .tree, let reader = activeReader,
              let key = browse.selectedTreePathKey,
              let idx = browse.flattenedRows.firstIndex(where: { $0.id == key }) else { return }
        let row = browse.flattenedRows[idx]
        guard let term = row.term else { return }
        if expand {
            guard term.level != .llt else { return }
            if !browse.expandedPathKeys.contains(key) {
                browse.toggleExpand(pathKey: key, node: term, reader: reader)
            } else if idx + 1 < browse.flattenedRows.count,
                      browse.flattenedRows[idx + 1].depth == row.depth + 1,
                      let child = browse.flattenedRows[idx + 1].term {
                let childRow = browse.flattenedRows[idx + 1]
                browse.selectTreeRow(chain: childRow.chain, reader: reader)
                browse.treeScrollRequest = ScrollRequest(targetID: childRow.id, flash: false)
                inspect(term: child, recordHistoryEntry: false)
            }
        } else {
            if browse.expandedPathKeys.contains(key) {
                browse.toggleExpand(pathKey: key, node: term, reader: reader)
            } else if row.chain.count >= 2 {
                let parentChain = Array(row.chain.dropLast())
                let parentKey = TreeNodeInstanceID.makePathKey(chain: parentChain)
                browse.selectTreeRow(chain: parentChain, reader: reader)
                browse.treeScrollRequest = ScrollRequest(targetID: parentKey, flash: false)
                if let parent = parentChain.last {
                    inspect(term: parent, recordHistoryEntry: false)
                }
            }
        }
    }

    // MARK: Unsaved Edit Protection (3-choice alerts covering Coding, Audit & Recent Tasks)
    func confirmDiscardUnsavedCodingIfNeeded(actionTitle: String) -> Bool {
        let currentDirty = coding.codingDirty || coding.session?.unsaved.value == true
        guard currentDirty else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "当前项目工作台有未保存的修改"
        alert.informativeText = "执行「\(actionTitle)」后，当前修改仅保留在本次运行的近期任务中。建议先保存草稿，或继续并在退出前导出完整报告。"
        alert.addButton(withTitle: "返回当前文件")
        alert.addButton(withTitle: "先保存草稿")
        alert.addButton(withTitle: "保留在近期任务并继续")
        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            saveDraftPack()
            return false
        }
        return response == .alertThirdButtonReturn
    }

    func confirmDiscardUnsavedAuditIfNeeded(actionTitle: String) -> Bool {
        guard auditHasUnsavedEdits else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "当前项目工作台有未保存的审核处置"
        alert.informativeText = "执行「\(actionTitle)」后，当前处置仅保留在本次运行的近期任务中。建议先导出完整审核报告。"
        alert.addButton(withTitle: "返回当前文件")
        alert.addButton(withTitle: "先导出审核报告")
        alert.addButton(withTitle: "保留在近期任务并继续")
        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            showAuditExportSheet = true
            return false
        }
        return response == .alertThirdButtonReturn
    }

    func closeCurrentCodingWithConfirm() {
        guard confirmDiscardUnsavedCodingIfNeeded(actionTitle: "关闭当前文件") else { return }
        closeCurrentCodingSession()
    }

    func closeCurrentAuditWithConfirm() {
        guard confirmDiscardUnsavedAuditIfNeeded(actionTitle: "关闭当前文件") else { return }
        closeCurrentAuditSession()
    }

    func switchToRecentSession(id: UUID) {
        guard let file = taskShelf.files.first(where: { $0.id == id }) else { return }
        if taskShelf.active[file.kind] == id {
            activeTab = file.kind == .coding ? .coding : .audit
            return
        }
        if file.kind == .coding {
            guard confirmDiscardUnsavedCodingIfNeeded(actionTitle: "切换至「\(file.filename)」") else { return }
        } else {
            guard confirmDiscardUnsavedAuditIfNeeded(actionTitle: "切换至「\(file.filename)」") else { return }
        }
        Task {
            do {
                try await restoreRecentSession(id: id)
            } catch {
                showToast(error.localizedDescription, severity: .p1)
            }
        }
    }

    func importAuditFile() {
        guard confirmDiscardUnsavedAuditIfNeeded(actionTitle: "导入新审核清单") else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "xlsx") ?? .data,
            UTType(filenameExtension: "xlsm") ?? .data,
            .commaSeparatedText,
            .tabSeparatedText
        ]
        panel.title = "导入已编码清单"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        activeTab = .audit
        isStartingAudit = true
        auditError = nil
        Task {
            do {
                let doc = try await Task.detached(priority: .userInitiated) {
                    try ListingParser.parse(url: url)
                }.value
                let defaultSheets = doc.defaultAuditSelection()
                if defaultSheets.isEmpty || (doc.focusGroup.auditCoreSheets.count > 1 && doc.summaries.count > 1) {
                    coding.document = doc
                    coding.pendingDocumentURL = url
                    coding.mapperMode = .auditImport
                    coding.showColumnMapper = true
                    isStartingAudit = false
                    return
                }
                auditSourceFilename = doc.sourceFilename
                try await startAudit(document: doc, sheets: defaultSheets)
                auditLastListingURL = url
                if let activeID = taskShelf.active[.audit] {
                    sessionSourceURLs[activeID] = url
                }
                if let audit {
                    auditResolutions = await audit.resolutions
                    auditConsistencyGroups = await audit.consistency()
                    auditSelectedRowID = audit.rows.first(where: { $0.risk != .ok })?.id ?? audit.rows.first?.id
                    auditRevision &+= 1
                }
            } catch {
                auditError = error.localizedDescription
                showToast(error.localizedDescription, severity: .p0)
            }
            isStartingAudit = false
        }
    }

    func reopenAuditColumnMapperFromFile() async {
        guard let url = auditLastListingURL else {
            showToast("未记录当前审核文件的原始路径，请重新导入清单", severity: .p2)
            return
        }
        guard confirmDiscardUnsavedAuditIfNeeded(actionTitle: "重新配置审核表单") else { return }
        isStartingAudit = true
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let doc = try await Task.detached(priority: .userInitiated) {
                try ListingParser.parse(url: url)
            }.value
            coding.document = doc
            coding.pendingDocumentURL = url
            coding.mapperMode = .auditImport
            coding.showColumnMapper = true
        } catch {
            auditError = error.localizedDescription
            showToast(error.localizedDescription, severity: .p0)
        }
        isStartingAudit = false
    }

    // MARK: Batch Coding Operations (Sprint V2-1 Two-Stage Import + Streaming Draft + Bundle Export)
    func importListingFile(openMapper: Bool = false) {
        if activeBatch != nil {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await self.saveActiveBatchIfNeeded()
                    self.presentListingOpenPanel(openMapper: openMapper)
                } catch {
                    self.handleBatchSaveFailure(error)
                }
            }
            return
        }
        guard confirmDiscardUnsavedCodingIfNeeded(actionTitle: "导入新编码清单") else { return }
        presentListingOpenPanel(openMapper: openMapper)
    }

    private func presentListingOpenPanel(openMapper: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "xlsx") ?? .data,
            UTType(filenameExtension: "xlsm") ?? .data,
            .commaSeparatedText,
            .tabSeparatedText,
            .plainText
        ]
        panel.title = "导入临床清单（仅本地只读解析）"
        panel.prompt = "导入"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await importListing(url: url, openMapperIfNeeded: openMapper) }
        }
    }

    private func multiFileLimitMessage(loadedFilename: String, skippedCount: Int) -> String {
        "项目工作台每次仅载入 1 份文件，已载入首份《\(loadedFilename)》，其余 \(skippedCount) 份未自动覆盖，请完成当前审阅后再分别导入。"
    }

    private func deduplicateExternalURLs(_ urls: [URL], checkRecentWindow: Bool) -> [URL] {
        let now = Date()
        if checkRecentWindow {
            recentExternalOpens = recentExternalOpens.filter { now.timeIntervalSince($0.value) < 2.0 }
        }
        var unique: [URL] = []
        var seenInBatch = Set<URL>()
        for url in urls {
            let std = url.standardizedFileURL
            if seenInBatch.contains(std) { continue }
            seenInBatch.insert(std)
            if checkRecentWindow {
                if let prev = recentExternalOpens[std], now.timeIntervalSince(prev) < 0.8 {
                    continue
                }
                recentExternalOpens[std] = now
            }
            unique.append(std)
        }
        return unique
    }

    func enqueueOrOpenExternalURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let unique = deduplicateExternalURLs(urls, checkRecentWindow: true)
        guard !unique.isEmpty else { return }
        if activeReader == nil || isBuildingIndex {
            for url in unique where !pendingOpenURLs.contains(where: { $0.standardizedFileURL == url }) {
                pendingOpenURLs.append(url)
            }
            if pendingOpenURLs.count > 1 {
                showToast(
                    "项目工作台每次仅载入 1 份文件，待词典载入完成后将载入首份《\(pendingOpenURLs[0].lastPathComponent)》，其余 \(pendingOpenURLs.count - 1) 份未自动覆盖。",
                    severity: .p2,
                    duration: 4.5
                )
            } else {
                showToast("已接收文件，待词典载入完成后自动打开", severity: .p3)
            }
            return
        }
        openExternalURLBatch(unique)
    }

    func handleDroppedFile(url: URL) {
        enqueueOrOpenExternalURLs([url])
    }

    private func openExternalURLBatch(_ urls: [URL]) {
        let unique = deduplicateExternalURLs(urls, checkRecentWindow: false)
        guard let first = unique.first else { return }
        if coding.isImporting || coding.isPreparingSelection || coding.showColumnMapper {
            let activeURL = coding.pendingDocumentURL?.standardizedFileURL
            let extras = unique.filter { $0 != activeURL }
            guard !extras.isEmpty else { return }
            let activeName = coding.pendingDocumentURL?.lastPathComponent
                ?? coding.document?.sourceFilename
                ?? coding.lastListingURL?.lastPathComponent
                ?? "当前文件"
            if coding.isImporting || coding.isPreparingSelection {
                if let existing = pendingMultiFileNotice {
                    pendingMultiFileNotice = (loadedFilename: existing.loadedFilename, skippedCount: existing.skippedCount + extras.count)
                } else {
                    pendingMultiFileNotice = (loadedFilename: activeName, skippedCount: extras.count)
                }
            }
            showToast(
                multiFileLimitMessage(
                    loadedFilename: pendingMultiFileNotice?.loadedFilename ?? activeName,
                    skippedCount: pendingMultiFileNotice?.skippedCount ?? extras.count
                ),
                severity: .p2,
                duration: 5.0
            )
            return
        }
        let skippedCount = unique.count - 1
        pendingMultiFileNotice = skippedCount > 0 ? (loadedFilename: first.lastPathComponent, skippedCount: skippedCount) : nil
        openSingleExternalFile(url: first)
    }

    private func openSingleExternalFile(url: URL) {
        let lower = url.lastPathComponent.lowercased()
        if lower.hasSuffix(".meddra-draft.json") || lower.hasSuffix(".json") {
            guard confirmDiscardUnsavedCodingIfNeeded(actionTitle: "载入审阅草稿包") else {
                pendingMultiFileNotice = nil
                return
            }
            coding.isImporting = true
            coding.pendingDocumentURL = url
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.loadDraftPack(url: url)
                self.flushPendingMultiFileNotice()
            }
        } else {
            guard confirmDiscardUnsavedCodingIfNeeded(actionTitle: "导入新编码清单") else {
                pendingMultiFileNotice = nil
                return
            }
            activeTab = .coding
            coding.isImporting = true
            coding.pendingDocumentURL = url
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.importListing(url: url, openMapperIfNeeded: false)
                self.flushPendingMultiFileNotice()
            }
        }
    }

    private func flushPendingMultiFileNotice() {
        guard let notice = pendingMultiFileNotice else { return }
        pendingMultiFileNotice = nil
        if coding.diagnosticBanner == nil && (coding.session != nil || coding.showColumnMapper || coding.draftMismatch != nil) {
            showToast(
                multiFileLimitMessage(loadedFilename: notice.loadedFilename, skippedCount: notice.skippedCount),
                severity: .p2,
                duration: 5.0
            )
        }
    }

    func importListing(url: URL, openMapperIfNeeded: Bool = false, autoExtractDemo: Bool = false) async {
        guard let reader = activeReader else {
            showToast("请先载入 MedDRA 词典版本", severity: .p2)
            return
        }
        coding.cancelActiveImportOperation()
        coding.cancelSuggestion()
        coding.cancelBaselineComparison()
        let gen = coding.importGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        coding.isImporting = true
        coding.diagnosticBanner = nil
        coding.cancelSuggestion()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let doc = try await Task.detached(priority: .userInitiated) {
                    try ListingParser.parse(url: url)
                }.value
                guard !Task.isCancelled, self.coding.importGeneration == gen, self.activeIdentity == expectedIdentity else { return }
                self.coding.document = doc
                self.coding.pendingDocumentURL = url
                self.coding.mapperMode = .newImport

                let defaults = doc.defaultCodingSelection()
                let needsMapper = !autoExtractDemo && (
                    openMapperIfNeeded ||
                    doc.summaries.contains(where: \.requiresHeaderConfirmation) ||
                    doc.summaries.contains(where: { !$0.headersVerified })
                )
                if needsMapper || defaults.isEmpty {
                    self.coding.isImporting = false
                    self.coding.showColumnMapper = true
                    if defaults.isEmpty {
                        self.showToast("未自动识别到待编码列，请在列映射中手动指定", severity: .p2)
                    }
                    return
                }

                let targetSheets = Set(defaults.map(\.sheetName))
                let prepared = try await Task.detached(priority: .userInitiated) {
                    try ListingParser.prepareSelection(doc, sheetNames: targetSheets)
                }.value
                guard !Task.isCancelled, self.coding.importGeneration == gen, self.activeIdentity == expectedIdentity else { return }
                let extraction = try await Task.detached(priority: .userInitiated) {
                    try ListingParser.extract(prepared, columnOverrides: defaults, selectedMetaColumns: doc.suggestedMetaColumns)
                }.value
                guard !Task.isCancelled, self.coding.importGeneration == gen, self.activeIdentity == expectedIdentity else { return }
                guard !self.projectDictionaryMismatch else { throw CodingError.invalidDecision("请先切回当前项目绑定的词典。") }
                let session = try await Task.detached(priority:.userInitiated) { try CodingSession(listing:extraction,reader:reader) }.value
                guard !Task.isCancelled, self.coding.importGeneration == gen, self.activeIdentity == expectedIdentity else { return }
                try self.installCoding(session,count:extraction.terms.count)
                try await self.prepareImportedBatch(session)
                if let activeID = self.taskShelf.active[.coding] {
                    self.sessionSourceURLs[activeID] = url
                }
                self.coding.codingTypeFilter = nil
                self.coding.document = nil
                self.coding.pendingDocumentURL = nil
                self.coding.lastListingURL = url
                self.coding.isImporting = false
                await self.runBatchSuggestions()
                guard self.coding.session === session, self.activeIdentity == expectedIdentity else { return }
                self.coding.selectedTermID = self.coding.pagedRows.first?.id
                self.syncCodingInspector()
                self.showToast("已导入 \(extraction.terms.count) 个不同术语（共 \(extraction.occurrenceCount) 处出现）", severity: .ok)
            } catch is CancellationError {
                guard self.coding.importGeneration == gen else { return }
                self.coding.isImporting = false
            } catch {
                guard self.coding.importGeneration == gen else { return }
                self.coding.isImporting = false
                self.coding.diagnosticBanner = (
                    title: "导入编码清单失败",
                    detail: "\(error.localizedDescription)\n请确认文件未加密、未损坏且编码列不包含 Excel 错误值（如 #N/A、#REF!）。",
                    severity: .p0
                )
                self.showToast("导入失败", severity: .p0)
            }
        }
        coding.activeImportTask = task
        await task.value
    }

    func reopenColumnMapperFromFile() async {
        guard let url = coding.lastListingURL else {
            showToast("当前会话来自草稿包，请重新导入源表格以调整列映射", severity: .p2)
            return
        }
        guard let reader = activeReader else { return }
        guard confirmDiscardUnsavedCodingIfNeeded(actionTitle: "重配列映射") else { return }
        coding.cancelActiveImportOperation()
        coding.cancelSuggestion()
        coding.cancelBaselineComparison()
        let gen = coding.importGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        coding.isImporting = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let didAccess = url.startAccessingSecurityScopedResource()
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            do {
                let doc = try await Task.detached(priority: .userInitiated) {
                    try ListingParser.parse(url: url)
                }.value
                guard !Task.isCancelled, self.coding.importGeneration == gen, self.activeIdentity == expectedIdentity else { return }
                self.coding.document = doc
                self.coding.pendingDocumentURL = url
                self.coding.mapperMode = .reconfigureCurrentFile
                self.coding.isImporting = false
                self.coding.showColumnMapper = true
            } catch is CancellationError {
                guard self.coding.importGeneration == gen else { return }
                self.coding.isImporting = false
            } catch {
                guard self.coding.importGeneration == gen else { return }
                self.coding.isImporting = false
                self.coding.diagnosticBanner = (
                    title: "重新读取源表格失败",
                    detail: error.localizedDescription,
                    severity: .p0
                )
            }
        }
        coding.activeImportTask = task
        await task.value
    }

    func prepareSelectedSheets(_ sheetNames: Set<String>) async -> ListingDocument? {
        guard let doc = coding.document, let expectedIdentity = activeIdentity else { return nil }
        coding.importGeneration &+= 1
        coding.activeImportTask?.cancel()
        let gen = coding.importGeneration
        coding.isPreparingSelection = true
        let task = Task.detached(priority: .userInitiated) {
            try ListingParser.prepareSelection(doc, sheetNames: sheetNames)
        }
        coding.activeImportTask = Task { _ = try? await task.value }
        do {
            let prepared = try await task.value
            guard !Task.isCancelled, coding.importGeneration == gen, activeIdentity == expectedIdentity else { return nil }
            coding.isPreparingSelection = false
            coding.document = prepared
            showToast("已完成 \(sheetNames.count) 个工作表的完整表头与隐私复核", severity: .ok)
            return prepared
        } catch is CancellationError {
            if coding.importGeneration == gen { coding.isPreparingSelection = false }
            return nil
        } catch {
            guard coding.importGeneration == gen else { return nil }
            coding.isPreparingSelection = false
            coding.diagnosticBanner = (
                title: "表头校验失败",
                detail: "\(error.localizedDescription)\n请检查所选工作表是否超过解压上限或包含不安全内容。",
                severity: .p0
            )
            showToast("表头校验失败", severity: .p0)
            return nil
        }
    }

    func applyColumnMapping(overrides: [ColumnOverride], metaColumns: [ColumnReference]) async {
        guard let doc = coding.document, let reader = activeReader else { return }
        let expectedIdentity = DictionaryIdentity(reader: reader)
        let pendingURL = coding.pendingDocumentURL
        coding.importGeneration &+= 1
        coding.activeImportTask?.cancel()
        coding.cancelBaselineComparison()
        let gen = coding.importGeneration
        coding.isImporting = true
        coding.cancelSuggestion()
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let extraction = try await Task.detached(priority: .userInitiated) {
                    let prepared = try ListingParser.prepareSelection(doc,sheetNames:Set(overrides.map(\.sheetName)))
                    return try ListingParser.extract(prepared, columnOverrides: overrides, selectedMetaColumns: metaColumns)
                }.value
                guard !Task.isCancelled, self.coding.importGeneration == gen, self.activeIdentity == expectedIdentity else { return }
                guard !self.projectDictionaryMismatch else { throw CodingError.invalidDecision("请先切回当前项目绑定的词典。") }
                let session = try await Task.detached(priority:.userInitiated) { try CodingSession(listing:extraction,reader:reader) }.value
                guard !Task.isCancelled, self.coding.importGeneration == gen, self.activeIdentity == expectedIdentity else { return }
                try self.installCoding(session,count:extraction.terms.count)
                try await self.prepareImportedBatch(session)
                if let activeID = self.taskShelf.active[.coding], let savedURL = pendingURL ?? self.coding.lastListingURL {
                    self.sessionSourceURLs[activeID] = savedURL
                }
                self.coding.codingTypeFilter = nil
                self.coding.document = nil
                if self.coding.mapperMode != .reconfigureCurrentFile || pendingURL != nil {
                    self.coding.lastListingURL = pendingURL
                }
                self.coding.pendingDocumentURL = nil
                self.coding.mapperMode = .newImport
                self.coding.showColumnMapper = false
                self.coding.isImporting = false
                self.coding.diagnosticBanner = nil
                await self.runBatchSuggestions()
                guard self.coding.session === session, self.activeIdentity == expectedIdentity else { return }
                self.coding.selectedTermID = self.coding.pagedRows.first?.id
                self.syncCodingInspector()
                self.showToast("列映射已应用：共提取 \(extraction.terms.count) 个不同术语", severity: .ok)
            } catch is CancellationError {
                guard self.coding.importGeneration == gen else { return }
                self.coding.isImporting = false
            } catch {
                guard self.coding.importGeneration == gen else { return }
                self.coding.isImporting = false
                self.coding.diagnosticBanner = (
                    title: "提取术语失败",
                    detail: error.localizedDescription,
                    severity: .p0
                )
                self.showToast("提取失败", severity: .p0)
            }
        }
        coding.activeImportTask = task
        await task.value
    }

    func runBatchSuggestions() async {
        guard !isCodingLocked, let session = coding.session, let reader = activeReader else { return }
        let expectedIdentity = DictionaryIdentity(reader: reader)
        lastAIBatch = nil
        coding.cancelSuggestion()
        coding.aiBatchProgress = nil; lastAIBatch = nil
        let run = coding.suggestionGeneration
        coding.isSuggesting = true
        coding.suggestionProgress = UISuggestionProgress(completed: 0, total: coding.summary?.totalTerms ?? 0)
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await session.suggestBatch(chunkSize:20,store:self.decisionStore) { [weak self] prog in
                    Task { @MainActor in
                        guard self?.coding.suggestionGeneration == run, self?.coding.isSuggesting == true, self?.coding.supplementingAI == false else { return }
                        self?.coding.suggestionProgress = UISuggestionProgress(completed: prog.completed, total: prog.total)
                    }
                }
                guard self.coding.suggestionGeneration == run, self.coding.session === session, self.activeIdentity == expectedIdentity else { return }
                await self.coding.refreshFromSession(reader: reader, rebuildSuggestionsCache: true, currentIdentity: { [weak self] in self?.activeIdentity })
                guard self.coding.suggestionGeneration == run, self.coding.session === session else { return }
                if self.isAIConfigured {
                    let startedAt = Date()
                    self.coding.aiBatchStartedAt = startedAt
                    self.coding.lastAIBatchElapsedSeconds = nil
                    self.coding.supplementingAI = true
                    defer {
                        if self.coding.suggestionGeneration == run {
                            self.coding.supplementingAI = false
                            self.coding.aiBatchStartedAt = nil
                        }
                    }
                    let eligibleBefore = await session.aiEligibleIDs
                    let batch = try await session.supplementAI(self.aiClient,pipeline:self.candidatePipeline,onBatch: { [weak self] deltas,progress in
                        guard let self, self.coding.suggestionGeneration == run,
                              self.coding.session === session, self.activeReader === reader else { return }
                        self.coding.applyBatch(deltas,progress,reader:reader)
                    })
                    let elapsed = self.coding.aiBatchProgress?.elapsedSeconds ?? Date().timeIntervalSince(startedAt)
                    self.coding.lastAIBatchElapsedSeconds = elapsed
                    await self.coding.refreshTables()
                    guard self.coding.suggestionGeneration == run else { return }
                    self.coding.recordAIBatchOutcome(batch: batch, eligibleBefore: eligibleBefore)
                    self.lastAIBatch = batch
                }
                guard self.coding.suggestionGeneration == run else { return }
                await MainActor.run {
                    self.coding.isSuggesting = false
                    self.coding.suggestionProgress = nil
                    self.showToast(self.lastAIBatch?.message ?? "匹配完成", severity:self.lastAIBatch?.firstError == nil ? .ok : .p2)
                }
            } catch LLMClient.Failure.confirmation {
                guard self.coding.suggestionGeneration == run, self.coding.session === session else { return }
                self.coding.isSuggesting = false
                self.coding.suggestionProgress = nil
                self.showToast("本地匹配完成，使用当前模型前请手动确认。",severity:.p2)
            } catch is CancellationError {
                if self.coding.suggestionGeneration == run, self.coding.session === session, self.activeIdentity == expectedIdentity {
                    await self.coding.refreshFromSession(reader: reader, rebuildSuggestionsCache: true, currentIdentity: { [weak self] in self?.activeIdentity })
                }
                guard self.coding.suggestionGeneration == run else { return }
                await MainActor.run {
                    self.coding.isSuggesting = false
                    self.coding.suggestionProgress = nil
                    self.showToast("已取消建议生成，已完成部分已保留", severity: .p2)
                }
            } catch CodingError.superseded {
                guard self.coding.suggestionGeneration == run else { return }
                await MainActor.run {
                    self.coding.isSuggesting = false
                    self.coding.suggestionProgress = nil
                }
            } catch {
                guard self.coding.suggestionGeneration == run else { return }
                await MainActor.run {
                    self.coding.isSuggesting = false
                    self.coding.suggestionProgress = nil
                    self.coding.diagnosticBanner = (title: "批量建议生成失败", detail: error.localizedDescription, severity: .p0)
                }
            }
        }
        coding.suggestTask = task
        await task.value
    }

    @discardableResult
    func compareBaseline(url: URL) async throws -> CodingDiffSummary {
        guard let session = coding.session, let reader = activeReader, !isCodingLocked else {
            throw CodingError.invalidDecision("请先载入本轮数据并切回绑定词典。")
        }
        coding.baselineGeneration &+= 1
        let gen = coding.baselineGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        coding.isComparingBaseline = true
        defer {
            if coding.baselineGeneration == gen {
                coding.isComparingBaseline = false
            }
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let loadTask = Task.detached(priority: .userInitiated) {
            try CodingBaseline.load(from: url)
        }
        await coding.baselineClearTask?.value
        let baseline = try await withTaskCancellationHandler(
            operation: { try await loadTask.value },
            onCancel: { loadTask.cancel() }
        )
        try Task.checkCancellation()
        guard coding.baselineGeneration == gen,
              coding.session === session,
              activeReader === reader,
              activeIdentity == expectedIdentity else {
            throw CodingError.superseded
        }
        let summary = try await session.compareBaseline(baseline)
        try Task.checkCancellation()
        guard coding.baselineGeneration == gen,
              coding.session === session,
              activeReader === reader,
              activeIdentity == expectedIdentity else {
            throw CodingError.superseded
        }
        coding.baselineDismissed = false
        coding.currentPage = 0
        await coding.refreshFromSession(reader: reader, rebuildSuggestionsCache: false, currentIdentity: { self.activeIdentity })
        return summary
    }

    @discardableResult
    func applyInheritedDecisions(termIDs: [String]? = nil) async throws -> Int {
        guard let session = coding.session, let reader = activeReader, !isCodingLocked else {
            throw CodingError.invalidDecision("请先载入本轮数据并切回绑定词典。")
        }
        let ids = coding.scopedIDs(termIDs)
        await coding.baselineClearTask?.value
        guard coding.session === session, activeReader === reader, !isCodingLocked, !coding.baselineDismissed,
              !coding.isComparingBaseline, coding.diffSummary != nil else { return 0 }
        coding.isApplyingInherited = true
        defer { coding.isApplyingInherited = false }
        if let termIDs, ids.count != termIDs.count { throw CodingError.invalidDecision("所选记录不在当前范围") }
        let targets = termIDs == nil ? coding.eligibleInheritance(ids) : ids
        let count = try await coding.withVisibleRows(targets, session: session) {
            try await session.applyInheritedDecisions(termIDs: targets)
        }
        guard coding.session === session else { throw CodingError.superseded }
        if count > 0 { coding.humanEditRevision += 1 }
        await coding.refreshFromSession(reader: reader, rebuildSuggestionsCache: false, currentIdentity: { self.activeIdentity })
        return count
    }

    func chooseBaselineFile() {
        guard coding.hasActiveSession, !isCodingLocked, !coding.isBaselineBusy else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .json]
        panel.title = "选择上轮编码清单或草稿"
        panel.message = "与当前清单比对，保留已有人工决定。"
        panel.prompt = "导入基线"
        if panel.runModal() == .OK, let url = panel.url {
            runCompareBaseline(url: url)
        }
    }

    func runCompareBaseline(url: URL) {
        guard coding.hasActiveSession, !isCodingLocked, !coding.isBaselineBusy else { return }
        let previousBaselineName = coding.diffSummary?.baselineSourceName
        coding.baselineTask?.cancel()
        coding.baselineTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let summary = try await self.compareBaseline(url: url)
                self.coding.diagnosticBanner = nil
                self.showToast(
                    "已载入切库基线《\(summary.baselineSourceName)》：可沿用 \(summary.eligible) 条，待复核 \(summary.dictionaryConflict + summary.modifiedVerbatim + summary.added) 条",
                    severity: .ok,
                    duration: 3.2
                )
            } catch is CancellationError {
                return
            } catch CodingError.superseded {
                return
            } catch {
                var detail = error.localizedDescription
                if let prev = previousBaselineName, !prev.isEmpty {
                    detail += "\n当前仍保留已载入的基线《\(prev)》。"
                }
                self.coding.diagnosticBanner = (
                    title: "导入上轮基线失败",
                    detail: detail,
                    severity: .p1
                )
                self.showToast("导入上轮基线失败", severity: .p0)
            }
        }
    }

    func clearBaselineComparison() {
        coding.cancelBaselineComparison()
        coding.baselineDismissed = true
        coding.diffSummary = nil
        coding.diffs = [:]
        coding.diffDisplayInfos = [:]
        coding.baselineMatchMode = nil
        coding.diffFilter = .all
        coding.currentPage = 0
        let previous = coding.baselineClearTask
        coding.baselineClearTask = Task { [session = coding.session] in
            await previous?.value
            await session?.clearBaselineComparison()
            guard coding.session === session, coding.baselineDismissed else { return }
            if let reader = activeReader, !isCodingLocked { await coding.refreshFromSession(reader:reader,currentIdentity:{ self.activeIdentity }) }
        }
        showToast("已退出对比", severity: .p3)
    }

    func presentInheritConfirmation(scope: CodingState.InheritConfirmScope) {
        guard coding.hasActiveSession, !isCodingLocked, !coding.isBaselineBusy, coding.diffSummary != nil else { return }
        switch scope {
        case .allEligible:
            guard (coding.diffSummary?.eligible ?? 0) > 0 else { return }
        case .selected(let termIDs):
            guard !termIDs.isEmpty else { return }
        }
        dismissToast()
        coding.inheritConfirmScope = scope
        coding.showTermMatchInheritSheet = true
    }

    func runApplyAllInheritedDecisions() {
        guard coding.hasActiveSession, !isCodingLocked, !coding.isBaselineBusy,
              (coding.diffSummary?.eligible ?? 0) > 0, let session = coding.session else { return }
        let targets = coding.eligibleInheritance(coding.scopedIDs(nil))
        guard !targets.isEmpty else { return }
        Task { @MainActor [weak self] in
            guard let self, self.coding.session === session else { return }
            do {
                let count = try await self.applyInheritedDecisions(termIDs: targets)
                self.coding.diagnosticBanner = nil
                self.showToast(
                    "已沿用 \(count) 条上轮签核编码，已自动跳过变更与词典冲突项",
                    severity: count > 0 ? .ok : .p2,
                    duration: 3.2
                )
            } catch is CancellationError {
                return
            } catch CodingError.superseded {
                return
            } catch {
                self.coding.diagnosticBanner = (
                    title: "沿用上轮签核失败",
                    detail: error.localizedDescription,
                    severity: .p1
                )
                self.showToast(error.localizedDescription, severity: .p0)
            }
        }
    }

    func runApplySelectedInheritedDecisions(termIDs: [String]? = nil) {
        guard coding.hasActiveSession, !isCodingLocked, !coding.isBaselineBusy else { return }
        let ids = termIDs ?? coding.snapshotIDs(.selected)
        guard !ids.isEmpty, let session = coding.session else { return }
        Task { @MainActor [weak self] in
            guard let self, self.coding.session === session else { return }
            do {
                let count = try await self.applyInheritedDecisions(termIDs: ids)
                self.coding.selectedRowIDs.removeAll()
                self.coding.diagnosticBanner = nil
                self.showToast("已沿用所选 \(count) 条上轮签核编码", severity: .ok, duration: 2.8)
            } catch is CancellationError {
                return
            } catch CodingError.superseded {
                return
            } catch {
                self.coding.diagnosticBanner = (
                    title: "所选记录未沿用（整批未变更）",
                    detail: "\(error.localizedDescription)\n请选择未变更且未经人工调整的记录。",
                    severity: .p1
                )
                self.showToast(error.localizedDescription, severity: .p0)
            }
        }
    }

    func acceptDisplayed(id:String,expectedLLT:UInt32) async throws {
        guard coding.isVisible(id), !isCodingLocked, let session = coding.session, let reader = activeReader else { throw CodingError.superseded }
        if coding.rowMode, let key = coding.focusedKey(for:id), let token = coding.revisionToken {
            _ = try await applyRowBatch([.init(key:key,termID:id)], input:.init(state:.accepted,lltCode:expectedLLT), expected:token)
            return
        }
        if coding.showUniqueTerms && !coding.effectiveRows.isEmpty {
            _ = try await applyUniqueDecision(ids:[id],sheets:coding.uniqueScopeSheets,
                overwriteExistingExceptions:false,input:.init(state:.accepted,lltCode:expectedLLT))
            return
        }
        if coding.rowMode && coding.effectiveRows.filter({ $0.row.id == id }).count != 1 { throw CodingError.superseded }
        let delta = try await coding.withVisibleRows([id],session:session) {
            try await session.acceptDisplayed(id:id,expectedLLT:expectedLLT)
        }
        guard coding.session === session, activeReader === reader else { throw CodingError.superseded }
        coding.humanEditRevision &+= 1
        coding.apply(delta,reader:reader)
    }

    @discardableResult
    func saveCodingDecisionToStore(rowID: String, toGlobal: Bool = false) async throws -> Promotion {
        guard !isCodingLocked, coding.isVisible(rowID), let session = coding.session, let reader = activeReader else {
            throw CodingError.superseded
        }
        guard let row = coding.displayedRow(rowID), let token = coding.revisionToken,
              token.dictionary == DictionaryIdentity(reader:reader),
              CodingTableRepresentable.canSaveDecisionRow(row, isLocked:false), let verifiedLLT = row.llt
        else { throw CodingError.invalidDecision("请先核对所有位置的现行编码。") }
        let store = toGlobal ? globalDecisionStore : decisionStore
        do {
            try await coding.withVisibleRows([rowID],session:session) {
                try await session.saveDecision(id:rowID,to:store,expected:token,displayedLLT:verifiedLLT.code)
            }
        } catch let conflict as DecisionConflict {
            guard coding.session === session, activeReader === reader else { throw CodingError.superseded }
            return presentGlobalConflict(.conflict(existing:conflict.existing,proposed:conflict.proposed))
        }
        guard coding.session === session, activeReader === reader else { throw CodingError.superseded }
        notifyDecisionStoreChanged()
        if coding.showEmbeddedInspector, coding.selectedTermID == rowID {
            await loadCodingRowDetail(id: rowID, lltCode: verifiedLLT.code)
        }
        return .saved
    }

    func openPinnedInSearch(_ item: PinnedItem) {
        switchWorkspace(to: .search)
        setLookupSubTab(.search)
        search.mode = .clinical
        search.query = String(item.code)
        Task { await performSearchImmediate(query: String(item.code), explicitSubmit: true) }
    }

    func reopenSearchHistoryEntry(_ entry: HistoryItem) {
        switchWorkspace(to: .search)
        setLookupSubTab(.search)
        if let adv = entry.advancedPayload {
            search.mode = .advanced
            search.advFirstText = adv.firstText
            search.advFirstOp = adv.firstOp
            search.advBoolOp = adv.boolOp
            search.advSecondText = adv.secondText
            search.advSecondOp = adv.secondOp
            runAdvancedSearch()
        } else {
            search.mode = .clinical
            search.query = entry.title
            Task { await performSearchImmediate(query: entry.title, explicitSubmit: true) }
        }
    }

    func submitCommandPaletteSearchQuery(_ query: String) {
        switchWorkspace(to: .search)
        setLookupSubTab(.search)
        search.mode = .clinical
        search.query = query
        Task { await performSearchImmediate(query: query, explicitSubmit: true) }
    }

    @discardableResult
    func requestAI(termID:String) async throws -> CodingRowDelta? {
        guard isAIConfigured else { return nil }
        guard coding.isVisible(termID) else { throw CodingError.superseded }
        guard !isCodingLocked, let session = coding.session, let reader = activeReader else { throw CodingError.superseded }
        let client = aiClient
        let result = try await coding.withVisibleRows([termID], session: session) {
            try await session.requestAI(id: termID, client: client)
        }
        guard let delta = result else { return nil }
        guard aiClient === client, coding.session === session, reader === activeReader else { throw CodingError.superseded }
        coding.apply(delta,reader:reader)
        return delta
    }

    @discardableResult
    func applyCodingDecision(termID: String, input: DecisionInput, toastMessage: String? = nil) async -> Bool {
        guard !isCodingLocked, coding.isVisible(termID), let session = coding.session, let reader = activeReader else { return false }
        do {
            if input.state == .modified && input.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw CodingError.invalidDecision("人工改码请填写审阅依据。")
            }
            if coding.showUniqueTerms && !coding.effectiveRows.isEmpty {
                let result = try await applyUniqueDecision(ids:[termID],sheets:coding.uniqueScopeSheets,
                    overwriteExistingExceptions:false,input:input)
                showToast("已更新 \(result.changed) 行，保留 \(result.preservedExceptions) 条特例",severity:.ok)
                return true
            }
            if let key = coding.focusedKey(for:termID), let token = coding.revisionToken {
                _ = try await applyRowBatch([.init(key:key,termID:termID)],input:input,expected:token)
                if let toastMessage { showToast(toastMessage,severity:.ok) }
                return true
            }
            if coding.rowMode && !coding.hasLegacyFilters && coding.effectiveRows.filter({ $0.row.id == termID }).count != 1 {
                throw CodingError.invalidDecision("请选定具体原始行或切换至去重原话。")
            }
            let delta = try await coding.withVisibleRows([termID], session: session) {
                try await session.applyDecision(termID: termID, input: input)
            }
            guard coding.session === session, activeReader === reader else { throw CodingError.superseded }
            coding.humanEditRevision += 1
            coding.apply(delta,reader:reader)
            if let toastMessage { showToast(toastMessage, severity: .ok) }
            return true
        } catch {
            coding.diagnosticBanner = (title: "审阅决定未保存", detail: error.localizedDescription, severity: .p1)
            showToast(error.localizedDescription, severity: .p0)
            return false
        }
    }

    func applyBatchDecisionToSelected(state: ReviewState, note: String = "", sheets:Set<String>? = nil, overwriteExistingExceptions:Bool = false) async {
        guard !isCodingLocked, let session = coding.session, let reader = activeReader else { return }
        let ids = coding.snapshotIDs(.selected)
        guard !ids.isEmpty else { return }
        if state == .accepted {
            await executeBatchAcceptExact(termIDs: ids)
            return
        }
        do {
            if coding.showUniqueTerms && !coding.effectiveRows.isEmpty {
                let result = try await applyUniqueDecision(ids:Set(ids),sheets:sheets ?? coding.uniqueScopeSheets,
                    overwriteExistingExceptions:overwriteExistingExceptions,input:.init(state:state,note:note))
                coding.selectedRowIDs.removeAll()
                showToast("已更新 \(result.changed) 行，保留 \(result.preservedExceptions) 条特例",severity:.ok)
                return
            }
            try await coding.withVisibleRows(ids, session: session) {
                try await session.applyBatchDecision(termIDs: ids, input: DecisionInput(state: state, note: note))
            }
            guard coding.session === session, reader === activeReader else { throw CodingError.superseded }
            coding.humanEditRevision += 1
            coding.selectedRowIDs.removeAll()
            await coding.refreshFromSession(reader: reader, rebuildSuggestionsCache: false, currentIdentity: { [weak self] in self?.activeIdentity })
            showToast("已批量更新 \(ids.count) 条记录为「\(state.shortLabelZh)」", severity: .ok)
        } catch {
            coding.diagnosticBanner = (title: "批量操作失败（整批未变更）", detail: error.localizedDescription, severity: .p1)
            showToast(error.localizedDescription, severity: .p0)
        }
    }

    func executeBatchAcceptExact(termIDs: [String]? = nil) async {
        guard !isCodingLocked, let session = coding.session, let reader = activeReader else { return }
        do {
            let ids = coding.scopedIDs(termIDs)
            guard !ids.isEmpty else { return }
            let result = try await coding.withVisibleRows(ids, session: session) {
                try await session.acceptExactMatches(termIDs: ids)
            }
            guard coding.session === session, reader === activeReader else { throw CodingError.superseded }
            coding.lastBatchResult = result
            if result.acceptedCount > 0 { coding.humanEditRevision += 1 }
            if termIDs != nil { coding.selectedRowIDs.removeAll() }
            await coding.refreshFromSession(reader: reader, rebuildSuggestionsCache: false, currentIdentity: { [weak self] in self?.activeIdentity })
            showToast("批量接受完成：已接受 \(result.acceptedCount) 条，跳过 \(result.skipped.count) 条", severity: result.acceptedCount > 0 ? .ok : .p2)
        } catch {
            coding.diagnosticBanner = (title: "批量接受失败", detail: error.localizedDescription, severity: .p0)
            showToast(error.localizedDescription, severity: .p0)
        }
    }

    func saveDraftPack() {
        guard let session = coding.session else { return }
        let panel = NSSavePanel()
        let baseName = (coding.sourceFilename as NSString).deletingPathExtension
        let ver = coding.boundDictionary?.version ?? ""
        panel.nameFieldStringValue = "\(baseName)-MedDRA-\(ver).meddra-draft.json"
        panel.allowedContentTypes = [.json]
        panel.title = "保存编码审阅草稿"
        panel.message = "草稿包不包含未勾选元数据与隐私列；请勿在备注中混入受试者个人信息。"
        if panel.runModal() == .OK, let url = panel.url {
            let uiRevision = coding.humanEditRevision
            Task {
                do {
                    _ = try await session.saveDraftPack(to: url)
                    let dirty = await session.isDirty
                    await MainActor.run {
                        guard self.coding.session === session else { return }
                        self.coding.hasUnsavedHumanEdits = dirty || self.coding.humanEditRevision != uiRevision
                        self.showToast("已保存草稿包：\(url.lastPathComponent)", severity: .ok)
                    }
                } catch {
                    await MainActor.run {
                        self.coding.diagnosticBanner = (title: "保存草稿失败", detail: error.localizedDescription, severity: .p0)
                        self.showToast("保存草稿失败", severity: .p0)
                    }
                }
            }
        }
    }

    func openDraftPack() {
        guard confirmDiscardUnsavedCodingIfNeeded(actionTitle: "载入审阅草稿包") else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.title = "载入审阅草稿包"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await loadDraftPack(url: url) }
        }
    }

    func loadDraftPack(url: URL) async {
        guard let reader = activeReader else {
            showToast("请先载入 MedDRA 词典版本", severity: .p2)
            return
        }
        coding.cancelActiveImportOperation()
        coding.cancelSuggestion()
        coding.cancelBaselineComparison()
        let gen = coding.importGeneration
        let expectedIdentity = DictionaryIdentity(reader: reader)
        coding.isImporting = true
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess { url.stopAccessingSecurityScopedResource() }
            if coding.importGeneration == gen {
                coding.isImporting = false
                if coding.document == nil {
                    coding.pendingDocumentURL = nil
                }
            }
        }
        do {
            let result = try await DraftPack.decodeDraftPack(
                url: url,
                currentRelease: reader.dictionaryVersion,
                currentSignature: reader.sourceSignature
            )
            guard !Task.isCancelled, coding.importGeneration == gen, activeIdentity == expectedIdentity else { return }
            switch result {
            case .ready(let pack):
                let restored = try CodingSession(draft: pack, reader: reader)
                try installCoding(restored,count:pack.terms.count)
                coding.codingTypeFilter = nil
                coding.document = nil
                coding.pendingDocumentURL = nil
                coding.lastListingURL = nil
                coding.diagnosticBanner = nil
                coding.draftMismatch = nil
                await runBatchSuggestions()
                guard coding.session === restored, activeReader === reader else { return }
                coding.selectedTermID = coding.pagedRows.first?.id
                activeTab = .coding
                syncCodingInspector()
                showToast("草稿包已恢复（绑定 MedDRA \(pack.dictionaryVersion)）", severity: .ok)
            case .versionMismatch(let info):
                coding.draftMismatch = DraftMismatchContext(mismatch: info, isVersionMismatch: true, sourceURL: url)
                activeTab = .coding
            case .signatureMismatch(let info):
                coding.draftMismatch = DraftMismatchContext(mismatch: info, isVersionMismatch: false, sourceURL: url)
                activeTab = .coding
            }
        } catch is CancellationError {
            return
        } catch {
            guard coding.importGeneration == gen else { return }
            coding.diagnosticBanner = (
                title: "载入审阅草稿失败",
                detail: "\(error.localizedDescription)\n请检查草稿文件是否完整且符合本工作站标准草稿格式。",
                severity: .p0
            )
            showToast("载入草稿失败", severity: .p0)
        }
    }

    func switchBackAndReloadDraft(_ ctx: DraftMismatchContext) async -> Bool {
        let pack = ctx.mismatch.pack
        guard let target = releases.first(where: { $0.version == pack.dictionaryVersion && $0.sourceSignature == pack.sourceSignature })
                ?? releases.first(where: { $0.version == pack.dictionaryVersion }) else {
            showToast("当前词典目录中未找到 MedDRA \(pack.dictionaryVersion)", severity: .p1)
            return false
        }
        selectRelease(target)
        await buildTask?.value
        guard let identity = activeIdentity,
              identity.version == pack.dictionaryVersion,
              identity.sourceSignature == pack.sourceSignature else {
            showToast("已切换版本但签名仍不一致，未自动套用旧草稿", severity: .p1)
            return false
        }
        await loadDraftPack(url: ctx.sourceURL)
        return true
    }

    func restartFromMismatchDraft(_ pack: DraftPack) async {
        guard let reader = activeReader else { return }
        do {
            let session = try CodingSession.restarting(draft: pack, reader: reader)
            try installCoding(session,count:pack.terms.count)
            coding.lastListingURL = nil
            coding.codingTypeFilter = nil
            coding.document = nil
            coding.pendingDocumentURL = nil
            coding.draftMismatch = nil
            await runBatchSuggestions()
            guard coding.session === session, activeReader === reader else { return }
            coding.selectedTermID = coding.pagedRows.first?.id
            syncCodingInspector()
            showToast("已保留原话，使用 MedDRA \(reader.dictionaryVersion)", severity: .p3)
        } catch {
            coding.diagnosticBanner = (title: "重建会话失败", detail: error.localizedDescription, severity: .p0)
        }
    }

    private func verifyExportIdentity(for session: CodingSession) -> Bool {
        guard !isCodingLocked, coding.session === session,
              let active = activeIdentity,
              let bound = coding.boundDictionary,
              active == bound else {
            showToast("活动词典版本已变化，请切回绑定版本后再导出", severity: .p0)
            return false
        }
        return true
    }

    func exportBundle(range: CodingState.ResultRange = .filtered) {
        guard let session = coding.session, verifyExportIdentity(for: session) else { return }
        guard !coding.isSuggesting else { return }
        let scope = coding.exportPlan(range).scope
        let fullExport = range == .all
        let panel = NSSavePanel()
        let baseName = (coding.sourceFilename as NSString).deletingPathExtension
        let ver = coding.boundDictionary?.version ?? ""
        panel.nameFieldStringValue = "\(baseName)-MedDRA-\(ver)-导出包"
        panel.title = "选择导出目录"
        panel.message = "将在指定位置创建新文件夹，包含 coded.csv、exceptions.csv、ignored.csv 与 manifest.json，不会覆盖已有目录。"
        panel.prompt = "导出包"
        if panel.runModal() == .OK, let url = panel.url {
            guard verifyExportIdentity(for: session) else { return }
            let uiRevision = coding.humanEditRevision
            Task {
                do {
                    let bundle = try await session.exportBundle(to: url,scope:scope)
                    if fullExport, self.coding.session === session, !self.coding.isSuggesting { await session.markSaved(revision: bundle.revision) }
                    let dirty = await session.isDirty
                    await MainActor.run {
                        guard self.coding.session === session else { return }
                        self.coding.hasUnsavedHumanEdits = dirty || self.coding.humanEditRevision != uiRevision
                        self.coding.showExportSummarySheet = false
                        self.showToast("已导出编码清单：\(bundle.directory.lastPathComponent)", severity: .ok)
                    }
                } catch {
                    await MainActor.run {
                        self.coding.diagnosticBanner = (title: "导出清单失败", detail: error.localizedDescription, severity: .p0)
                        self.showToast("导出失败", severity: .p0)
                    }
                }
            }
        }
    }

    func exportCodedCSV(range: CodingState.ResultRange = .filtered, frozen: CodingScope? = nil) {
        guard let session = coding.session, verifyExportIdentity(for: session) else { return }
        let scope = frozen ?? coding.exportPlan(range).scope
        let panel = NSSavePanel()
        let baseName = (coding.sourceFilename as NSString).deletingPathExtension
        let ver = coding.boundDictionary?.version ?? ""
        panel.nameFieldStringValue = "\(baseName)-正式编码清单-MedDRA-\(ver).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.title = "导出正式编码清单 CSV"
        if panel.runModal() == .OK, let url = panel.url {
            guard verifyExportIdentity(for: session) else { return }
            let uiRevision = coding.humanEditRevision
            Task {
                do {
                    let data = try await session.exportCodedCSV(scope:scope)
                    let stillValid = await MainActor.run { self.verifyExportIdentity(for: session) }
                    guard stillValid else { return }
                    try data.write(to: url, options: .atomic)
                    let dirty = await session.isDirty
                    await MainActor.run {
                        guard self.coding.session === session else { return }
                        self.coding.hasUnsavedHumanEdits = dirty || self.coding.humanEditRevision != uiRevision
                        self.coding.showExportSummarySheet = false
                        self.showToast("已导出正式编码清单：\(url.lastPathComponent)", severity: .ok)
                    }
                } catch {
                    await MainActor.run {
                        self.coding.diagnosticBanner = (title: "导出正式编码 CSV 失败", detail: error.localizedDescription, severity: .p0)
                        self.showToast("导出失败", severity: .p0)
                    }
                }
            }
        }
    }

    func exportExceptionsCSV(range: CodingState.ResultRange = .filtered, frozen: CodingScope? = nil) {
        let scope = frozen ?? coding.exportPlan(range).scope
        guard let session = coding.session, verifyExportIdentity(for: session) else { return }
        let panel = NSSavePanel()
        let baseName = (coding.sourceFilename as NSString).deletingPathExtension
        let ver = coding.boundDictionary?.version ?? ""
        panel.nameFieldStringValue = "\(baseName)-异常与拆分清单-MedDRA-\(ver).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.title = "导出异常与复合拆分清单 CSV"
        if panel.runModal() == .OK, let url = panel.url {
            guard verifyExportIdentity(for: session) else { return }
            Task {
                do {
                    let data = try await session.exportExceptionsCSV(scope:scope)
                    let stillValid = await MainActor.run { self.verifyExportIdentity(for: session) }
                    guard stillValid else { return }
                    try data.write(to: url, options: .atomic)
                    await MainActor.run {
                        self.coding.showExportSummarySheet = false
                        self.showToast("已导出异常清单：\(url.lastPathComponent)", severity: .ok)
                    }
                } catch {
                    await MainActor.run {
                        self.coding.diagnosticBanner = (title: "导出异常 CSV 失败", detail: error.localizedDescription, severity: .p0)
                        self.showToast("导出失败", severity: .p0)
                    }
                }
            }
        }
    }

    func exportSMQCSV(smq: SMQ) {
        guard let reader = activeReader else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SMQ-\(smq.code)-MedDRA-\(reader.dictionaryVersion).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.title = "导出 SMQ 成员清单 CSV"
        if panel.runModal() == .OK, let url = panel.url {
            let includeNC = browse.includeNonCurrent
            Task {
                let csvString = await Task.detached(priority: .userInitiated) {
                    reader.exportSMQCSV(code: smq.code, includeNonCurrent: includeNC)
                }.value
                do {
                    try Data(csvString.utf8).write(to: url, options: .atomic)
                    await MainActor.run {
                        self.showToast("已导出 SMQ \(smq.code) 成员 CSV", severity: .ok)
                    }
                } catch {
                    await MainActor.run {
                        self.showToast("导出失败：\(error.localizedDescription)", severity: .p0)
                    }
                }
            }
        }
    }

    func switchBackToVersion(_ version: String, preferredSignature: String? = nil) {
        let target: MedDRARelease?
        if let preferredSignature {
            target = releases.first(where: { $0.version == version && $0.sourceSignature == preferredSignature })
                ?? releases.first(where: { $0.version == version })
        } else {
            target = releases.first(where: { $0.version == version })
        }
        if let target {
            selectRelease(target)
        } else {
            showToast("当前词典目录中未找到 MedDRA \(version)", severity: .p1)
        }
    }

    // MARK: Coding Single-Key Review (D expands embedded inspector WITHOUT leaving Coding tab!)
    func handleCodingShortcut(_ char: String) {
        let key = char.lowercased()
        if activeTab == .coding, !hasAnyOverlayOpen, let session = coding.session,
           workbenchMode == .review, coding.rowMode, coding.selectedModel == nil,
           let table = coding.selectedTable,
           let selectedRow = coding.selectedOriginalRowBySheet[table.sheetName],
           let idx = coding.visibleIndices().first(where: { table.rows[$0].originalRowNumber == selectedRow }) {
            let handle = table.rows[idx]
            if handle.termID == nil, let sub = handle.submitted {
                if ["a", "e", "r", "u"].contains(key) && isCodingLocked {
                    showToast("词典版本与导入时不一致，请先切回原版本", severity: .p0)
                    return
                }
                switch key {
                case "e":
                    guard let token = coding.revisionToken else { return }
                    coding.recodeTarget = RecodeTarget(
                        termID: "\(sub.id.sheet):\(sub.id.row):\(sub.id.column)",
                        rawTerm: sub.rawTerm,
                        codingType: sub.domain,
                        decision: nil,
                        suggestion: nil,
                        initialLLTCode: handle.effective?.llt?.code ?? sub.submittedLLT,
                        titleOverride: "审核改码",
                        onSaveOverride: { lltCode, _, note in
                            do {
                                try await self.applyReview(ids: [sub.id], lltCode: lltCode, note: note, expected: token)
                                self.showToast("已修订为 LLT \(String(lltCode))", severity: .ok)
                                return true
                            } catch {
                                self.showToast(error.localizedDescription, severity: .p0)
                                return false
                            }
                        }
                    )
                    return
                case "u":
                    guard coding.canUndoRowOverride else { return }
                    Task {
                        guard self.coding.session === session else { return }
                        do {
                            try await self.undoRowOverride()
                            self.showToast("已撤销上次处置", severity: .p3)
                        } catch {
                            self.showToast(error.localizedDescription, severity: .p1)
                        }
                    }
                    return
                case "d":
                    if let code = handle.effective?.llt?.code ?? sub.submittedLLT,
                       let term = activeReader?.term(code: code, level: .llt) {
                        inspect(term: term, recordHistoryEntry: false)
                        withAnimation(.easeOut(duration: 0.16)) { coding.showEmbeddedInspector = true }
                    }
                    return
                default:
                    return
                }
            }
        }
        guard activeTab == .coding, !hasAnyOverlayOpen, let session = coding.session, let model = coding.selectedModel else { return }
        if ["a", "e", "r", "u"].contains(key) && isCodingLocked {
            showToast("词典版本与导入时不一致，请先切回原版本", severity: .p0)
            return
        }
        if coding.rowMode && ["a","r","u"].contains(key) {
            if key == "a" && (model.isCompound || model.isNonCurrent) {
                showToast(model.isCompound ? "复合事件禁止一键接受" : "非现行 LLT 不能直接接受",severity:.p1)
                return
            }
            guard let position = coding.focusedKey(for:model.id), let token = coding.revisionToken,
                  let row = coding.displayedRow(model.id) else { return }
            if key == "a" && !CodingTableRepresentable.canAcceptDisplayedRow(row,isLocked:false) { return }
            let input = DecisionInput(state:key == "a" ? .accepted : key == "r" ? .rejected : .pending,
                                      lltCode:key == "a" ? row.llt?.code : nil)
            Task {
                guard activeTab == .coding, coding.session === session, coding.selectedTermID == model.id,
                      coding.focusedKey(for:model.id) == position else { return }
                do {
                    _ = try await applyRowBatch([.init(key:position,termID:model.id)],input:input,expected:token)
                    showToast(key == "a" ? "已采纳" : key == "r" ? "已忽略" : "已清除人工决定",severity:.ok)
                } catch { showToast(error.localizedDescription,severity:.p1) }
            }
            return
        }
        switch key {
        case "o":
            coding.toggleOccurrenceExpansion(termID: model.id)
        case "a":
            if model.isCompound {
                showToast("复合事件禁止一键接受，请待质疑拆分或人工改码", severity: .p1)
                return
            }
            if model.isNonCurrent || model.topHit?.clinicalWarning?.type == .nonCurrentLLT || model.topHit?.term.current == false {
                showToast("原词对应非现行 LLT，不能直接接受，请核实后人工改码 (E)", severity: .p1)
                return
            }
            guard let code = coding.displayedRow(model.id)?.llt?.code, let displayed = activeReader?.term(code:code,level:.llt), displayed.current else {
                showToast("暂无现行 LLT 建议，请先选码", severity: .p1)
                return
            }
            Task {
                guard self.activeTab == .coding, self.coding.session === session, self.coding.selectedTermID == model.id else { return }
                do {
                    try await acceptDisplayed(id:model.id,expectedLLT:displayed.code)
                    showToast("已确认 LLT " + displayed.codeText)
                } catch { showToast(error.localizedDescription,severity:.p1) }
            }
        case "e":
            if coding.rowMode, let table = coding.selectedTable,
               coding.selectedOriginalRowBySheet[table.sheetName] == nil {
                let matches = coding.visibleIndices().filter { table.rows[$0].coding?.id == model.id }
                if matches.count == 1 {
                    coding.selectedOriginalRowBySheet[table.sheetName] = table.rows[matches[0]].originalRowNumber
                }
            }
            let position = coding.focusedKey(for:model.id)
            guard !coding.rowMode || position != nil else { return }
            let effective = coding.effectiveRows.first {
                $0.row.id == model.id && (position == nil || OccurrenceKey($0.occurrence) == position) &&
                    (coding.rowMode || coding.uniqueSheetScope == nil || $0.occurrence.sheet == coding.uniqueSheetScope)
            }
            let mixed = coding.displayedRow(model.id)?.sourceKind == .conflict
            let scopeCtx: RecodeRowScopeContext? = {
                if !coding.showUniqueTerms,
                   let sheet = coding.selectedSheetName,
                   let rowNum = coding.selectedOriginalRowBySheet[sheet] {
                    let isExc = coding.selectedTable?.rows.first(where: { $0.originalRowNumber == rowNum })?.isException ?? false
                    return coding.makeRowScopeContext(termID: model.id, sheetName: sheet, originalRowNumber: rowNum, isCurrentRowException: isExc)
                }
                return coding.makeUniqueScopeContext(termID: model.id)
            }()
            coding.recodeTarget = RecodeTarget(
                termID: model.id,
                rawTerm: model.rawTerm,
                codingType: model.codingType,
                decision: mixed ? nil : effective?.decision ?? model.decision,
                suggestion: mixed ? nil : model.suggestion,
                preselectedLLT: coding.displayedRow(model.id)?.llt.flatMap { activeReader?.term(code:$0.code,level:.llt) }.flatMap { $0.current ? $0 : nil },
                rowScopeContext: scopeCtx
            )
        case "r":
            Task {
                guard self.activeTab == .coding, self.coding.session === session, self.coding.selectedTermID == model.id else { return }
                await applyCodingDecision(
                    termID: model.id,
                    input: DecisionInput(state: .rejected, note: model.decision.note),
                    toastMessage: "已忽略"
                )
            }
        case "u":
            Task {
                guard self.activeTab == .coding, self.coding.session === session, self.coding.selectedTermID == model.id else { return }
                await applyCodingDecision(
                    termID: model.id,
                    input: DecisionInput(state: .pending, note: model.decision.note),
                    toastMessage: "已清除人工决定"
                )
            }
        case "d":
            if coding.showEmbeddedInspector {
                withAnimation(.easeOut(duration: 0.16)) { coding.showEmbeddedInspector = false }
                if coding.inspectorIsExplicitCandidate {
                    coding.inspectorIsExplicitCandidate = false
                    coding.inspectorOwnerTermID = nil
                }
            } else if model.displayLLT != nil {
                openCodingRowInspector(model)
            } else if model.isCompound {
                showToast("复合事件无默认单码，请单击下方拆分子项查看详情", severity: .p2)
            } else {
                showToast("当前行暂无可检视的 LLT 术语", severity: .p2)
            }
        default:
            break
        }
    }

    private func friendlyCoreError(_ error: Error) -> String {
        if let err = error as? MedDRAError {
            switch err {
            case .invalidIndex(let msg): return "索引文件无效：\(msg)"
            case .invalidSource(let msg): return "词典源文件错误：\(msg)"
            case .sourceChanged: return "词典文件在读取期间发生变更，请重新扫描后重试。"
            }
        }
        return error.localizedDescription
    }
}

extension AppState {
    func startCodingAudit() async throws {
        guard let session = coding.session, !isCodingLocked, activeIdentity == session.dictionary else { throw CodingError.superseded }
        let result = try await session.makeCodingAudit()
        guard coding.session === session, activeIdentity == result.dictionary else { throw CodingError.superseded }
        captureView(.audit)
        try taskShelf.open(.audit(result),count:result.rows.count,dictionary:result.dictionary,sourceFilename:coding.sourceFilename)
        resetAudit()
        audit = result
        auditSourceFilename = coding.sourceFilename
    }
    @discardableResult
    func applyRowBatch(_ targets:[RowDecisionTarget],input:DecisionInput,expected:CodingRevision) async throws -> RowEditResult {
        guard let session = coding.session, !isCodingLocked, expected == coding.revisionToken,
              activeIdentity == expected.dictionary, coding.rowMode, let table = coding.selectedTable,
              let column = table.targetColumnIndex else { throw CodingError.superseded }
        let visible = Set(coding.visibleIndices().map { table.rows[$0].originalRowNumber })
        guard targets.allSatisfy({ $0.key.sheet == table.sheetName && $0.key.column == column && visible.contains($0.key.row) })
        else { throw CodingError.superseded }
        let result = try await coding.withVisibleRows([],session:session) {
            try await session.applyRowBatch(targets,input:input,expected:expected)
        }
        try await finishRowEdit(session)
        return result
    }

    @discardableResult
    func applyUniqueDecision(ids:Set<String>,sheets:Set<String>,overwriteExistingExceptions:Bool,
                             input:DecisionInput,expected:CodingRevision? = nil) async throws -> RowEditResult {
        guard let session = coding.session, !isCodingLocked, let token = coding.revisionToken,
              activeIdentity == token.dictionary, expected == nil || expected == token,
              sheets.isSubset(of:coding.uniqueScopeSheets), ids.isSubset(of:Set(coding.allFilteredRowIDs()))
        else { throw CodingError.superseded }
        let result = try await coding.withVisibleRows([],session:session) {
            try await session.applyGroupDecision(termIDs:ids,sheets:sheets,overwriteExistingExceptions:overwriteExistingExceptions,
                                                 input:input,expected:token)
        }
        try await finishRowEdit(session)
        return result
    }

    private func finishRowEdit(_ session:CodingSession) async throws {
        guard coding.session === session else { throw CodingError.superseded }
        coding.hasUnsavedHumanEdits = true
        coding.humanEditRevision &+= 1
        await coding.refreshTables()
        if workbenchMode == .review { workbenchGroups = await session.consistency() }
        guard coding.session === session, coding.showEmbeddedInspector, let id = coding.selectedTermID else { return }
        coding.cancelDetail()
        syncCodingInspector()
        coding.inspectorOwnerTermID = id
        await loadCodingRowDetail(id:id)
    }

    func applyRowDecision(termID:String,input:DecisionInput,scope:RowOverrideScope? = nil) async throws {
        guard let token = coding.revisionToken else { throw CodingError.superseded }
        _ = try await applyRowDecision(termID:termID,input:input,scope:scope,expected:token)
    }

    @discardableResult
    func applyRowDecision(termID:String,input:DecisionInput,scope:RowOverrideScope? = nil,
                          expected:CodingRevision?) async throws -> RowEditResult {
        guard coding.session != nil, !isCodingLocked, let token = coding.revisionToken,
              activeIdentity == token.dictionary, expected == token,
              let table = coding.selectedTable, let column = table.targetColumnIndex else { throw CodingError.superseded }
        let target = scope ?? .allMatchingInSheet(sheetName:table.sheetName,termID:termID)
        switch target {
        case .singleRow(let sheet,let row):
            let key = OccurrenceKey(sheet:sheet,column:column,row:row)
            return try await applyRowBatch([.init(key:key,termID:termID)],input:input,expected:token)
        case .allMatchingInSheet(let sheet,let id,let overwrite):
            guard table.sheetName == sheet, id == termID else { throw CodingError.superseded }
            let sole = input.state == .modified && coding.occurrenceCountBySheetTerm[sheet]?[id] == 1
            return try await applyUniqueDecision(ids:[id],sheets:[sheet],overwriteExistingExceptions:overwrite || sole,
                                                 input:input,expected:token)
        }
    }
    func undoRowOverride() async throws {
        guard let session = coding.session, !isCodingLocked, coding.canUndoRowOverride, let token = coding.revisionToken else { throw CodingError.superseded }
        try await session.undoRowOverride(expected:token)
        try await finishRowEdit(session)
    }
    func bindOriginalFile() {
        guard coding.session != nil, !isCodingLocked else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "xlsx") ?? .data,
            .commaSeparatedText,
            .tabSeparatedText
        ]
        panel.title = "重新关联原 Excel / CSV 文件"
        panel.message = "请选择与保存草稿时完全相同的原始文件，系统将校验文件指纹与列位置。"
        panel.prompt = "关联原文件"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await bindOriginal(url: url)
                coding.lastListingURL = url
                coding.showUniqueTerms = false
                showToast("已成功关联原文件，现可查看全列原表并导出纯临床 Excel", severity: .ok)
            } catch {
                showToast(error.localizedDescription, severity: .p1)
            }
        }
    }
    func bindOriginal(url:URL) async throws {
        guard let session = coding.session, !isCodingLocked else { throw CodingError.superseded }
        let columns = coding.columnOverrides, metadata = coding.selectedMetaColumns
        let extraction = try await Task.detached {
            try ListingParser.extract(ListingParser.parse(url:url),columnOverrides:columns,selectedMetaColumns:metadata)
        }.value
        guard coding.session === session, !isCodingLocked else { throw CodingError.superseded }
        try await session.bindOriginal(extraction)
        await coding.refreshTables()
    }
    func exportClinicalExcel(to url:URL) async throws -> ExcelExportReceipt {
        guard let session = coding.session, !isCodingLocked, activeIdentity == session.dictionary else { throw CodingError.superseded }
        let targets = coding.targetColumns
        let batch = activeBatch
        let receipt = try await session.exportClinicalExcel(to:url,targets:targets)
        if let batch {
            do {
                guard coding.session === session, projectID == batch.projectID else { throw CodingError.superseded }
                let entry = try MedDRACore.ExportReceipt(excel:receipt,batch:batch,targets:targets)
                try await saveActiveBatch(receipt:entry)
            } catch {
                showToast("文件已导出，导出历史未保存，请核对批次版本。",severity:.p1)
            }
        }
        return receipt
    }
}

extension AppState {
    func refreshProjects() async throws {
        let generation = projectGeneration, id = projectID
        let list = try await projectStore.projects()
        let records = try await projectStore.recordsIfSelected(id)
        let queries = try await projectStore.queriesIfSelected(id)
        guard generation == projectGeneration else { throw CodingError.superseded }
        projects = list
        selectedProject = list.first { $0.id == id }
        projectBatches = records
        projectQueries = queries
    }

    @discardableResult
    func saveProject(_ project:StudyProject) async throws -> StudyProject {
        let saved = try await projectStore.saveProject(project,expectedRevision:project.revision)
        if projectID == saved.id { try await selectProject(saved.archived ? nil : saved) }
        try await refreshProjects()
        return saved
    }

    func selectProject(_ project:StudyProject?) async throws {
        projectGeneration += 1
        let ticket = projectGeneration
        let store:DecisionStore?
        if let project {
            guard !project.archived else { throw CodingError.invalidDecision("该项目已归档。") }
            store = try await projectStore.decisions(for:project.id,dictionary:project.dictionary,global:globalDecisionStore)
        } else { store = nil }
        let records = try await projectStore.recordsIfSelected(project?.id)
        let ledger = try await projectStore.queriesIfSelected(project?.id)
        guard ticket == projectGeneration else { throw CodingError.superseded }
        if project?.id != projectID || project?.dictionary != selectedProject?.dictionary {
            cancelDictionaryWork()
            coding.cancelActiveImportOperation()
            closeCurrentCodingSession()
            closeCurrentAuditSession()
            quick = nil
            workbenchGroups = []
            pendingLocation = nil
        }
        selectedProject = project
        projectDecisionStore = store
        projectBatches = records
        projectQueries = ledger
        notifyDecisionStoreChanged()
    }

    func restoreProjectContext(_ file:RecentSessionFile.Session) async throws {
        let session: CodingSession
        switch file {
        case .coding(let value): session = value
        case .audit(let engine): session = engine.session
        }
        let owner = batchOwners[session.batchID]
        if owner != projectID {
            let list = try await projectStore.projects()
            let target = list.first { $0.id == owner }
            guard owner == nil || target != nil else { throw CodingError.superseded }
            try await selectProject(target)
        }
        workbenchMode = await session.mode
        workbenchGroups = await session.consistency()
    }

    private func prepareImportedBatch(_ session:CodingSession, cutDate:Date = Date(), label:String = "") async throws {
        guard !projectDictionaryMismatch else { throw CodingError.invalidDecision("请切回项目绑定的词典后再导入。") }
        let mode = await session.mode, groups = await session.consistency()
        guard coding.session === session else { throw CodingError.superseded }
        workbenchMode = mode
        workbenchGroups = groups
        if let selectedProject { try await archiveTemporaryBatch(to:selectedProject,cutDate:cutDate,label:label) }
    }

    func archiveTemporaryBatch(to project:StudyProject,cutDate:Date = Date(),label:String = "") async throws {
        guard let session = coding.session, activeBatch == nil, !project.archived,
              session.dictionary == activeIdentity, project.dictionary == session.dictionary,
              projectID == nil || projectID == project.id else { throw CodingError.superseded }
        let ticket = projectGeneration
        let store = try await projectStore.decisions(for:project.id,dictionary:project.dictionary,global:globalDecisionStore)
        let history = try await projectStore.recommendedBaseline(for:project.id,before:cutDate,
            excluding:session.batchID,dictionary:session.dictionary)
        if let history {
            let baseline = try await projectStore.baseline(history,dictionary:session.dictionary)
            guard coding.session === session, ticket == projectGeneration else { throw CodingError.superseded }
            coding.diffSummary = try await session.compareBaseline(baseline)
        }
        let snapshot = try await session.checkpoint()
        guard coding.session === session, ticket == projectGeneration else { throw CodingError.superseded }
        let saved = try await projectStore.saveBatch(snapshot,to:project.id,expectedRevision:0,
            cutDate:cutDate,label:label,baseline:history)
        batchOwners[saved.id] = project.id
        guard coding.session === session, ticket == projectGeneration else { throw CodingError.superseded }
        selectedProject = project
        projectDecisionStore = store
        workbenchMode = saved.mode
        await session.markSaved(revision:snapshot.editRevision)
        try await refreshProjects()
        notifyDecisionStoreChanged()
    }

    func saveActiveBatch(receipt:MedDRACore.ExportReceipt? = nil) async throws {
        guard let batch = activeBatch, let session = coding.session, !isCodingLocked else { throw CodingError.superseded }
        let snapshot = try await session.checkpoint()
        let next = try await projectStore.saveBatch(snapshot,to:batch.projectID,
            expectedRevision:batch.revision,receipt:receipt)
        await session.markSaved(revision:snapshot.editRevision)
        guard coding.session === session else { throw CodingError.superseded }
        workbenchMode = next.mode
        coding.hasUnsavedHumanEdits = await session.isDirty
        try await refreshProjects()
    }

    private struct BatchSaveBlocked: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    func saveBeforeSwitchingBatch(to next: UUID) async throws {
        guard let current = activeBatch, current.id != next, let session = coding.session else { return }
        do {
            try await saveActiveBatch()
            guard coding.session === session, !session.unsaved.value else { throw CodingError.superseded }
        } catch {
            handleBatchSaveFailure(error)
            throw BatchSaveBlocked(reason:error.localizedDescription)
        }
    }

    func openBatch(_ record:StudyBatchRecord, original:URL? = nil) async throws {
        guard let reader = activeReader, record.dictionary == activeIdentity, projectID == record.projectID
        else { throw CodingError.invalidDecision("请先选择对应项目及批次使用的词典。") }
        let ticket = projectGeneration
        let previous = coding.session
        if let existing = taskShelf.files.first(where: {
            if case .coding(let session) = $0.session { return session.batchID == record.id }
            return false
        }) {
            try await restoreRecentSession(id:existing.id)
        } else {
            try await saveBeforeSwitchingBatch(to:record.id)
            let session = try await projectStore.open(record,reader:reader)
            if let baseline = try await projectStore.savedBaseline(for:record) {
                _ = try await session.compareBaseline(baseline)
            }
            try await session.suggestBatch(store:decisionStore)
            guard activeReader === reader, ticket == projectGeneration, coding.session === previous,
                  activeBatch == nil || previous?.unsaved.value == false else { throw CodingError.superseded }
            try installCoding(session,count:record.stats.uniqueTerms)
            batchOwners[record.id] = record.projectID
            workbenchMode = await session.mode
            workbenchGroups = await session.consistency()
            await coding.refreshFromSession(reader:reader)
        }
        if let original { try await bindOriginal(url:original) }
        guard let session = coding.session, session.batchID == record.id else { throw CodingError.superseded }
        workbenchMode = await session.mode
        workbenchGroups = await session.consistency()
        activeTab = .coding
    }

    func setWorkbenchMode(_ value:WorkbenchMode) async throws {
        guard let session = coding.session, let revision = coding.revisionToken else { throw CodingError.superseded }
        coding.cancelSuggestion()
        try await session.switchMode(value,expected:revision)
        guard coding.session === session else { throw CodingError.superseded }
        workbenchMode = value
        await coding.refreshTables()
    }

    func applyReview(ids:Set<ReviewRowID>,lltCode:UInt32?,note:String = "",expected:CodingRevision) async throws {
        guard let session = coding.session, !isCodingLocked, expected == coding.revisionToken else { throw CodingError.superseded }
        if coding.rowMode, ids.count == 1, let id = ids.first, let table = coding.selectedTable,
           id.sheet == table.sheetName, id.column == table.targetColumnIndex {
            guard coding.visibleIndices().contains(where:{ table.rows[$0].submitted?.id == id }) else { throw CodingError.superseded }
        }
        try await coding.withVisibleRows([],session:session) {
            try await session.applyReview(ids:ids,lltCode:lltCode,note:note,expected:expected)
        }
        try await finishRowEdit(session)
    }

    func promoteDecisionToGlobal(_ value:SavedDecision,replacing existing:SavedDecision? = nil) async throws -> Promotion {
        guard let store = projectDecisionStore, let reader = activeReader, !projectDictionaryMismatch else { throw CodingError.superseded }
        let result = try await store.promoteDecisionToGlobal(value,replacing:existing,reader:reader)
        notifyDecisionStoreChanged()
        return result
    }

    func locateQuery(_ query:StudyQueryRecord,original:URL? = nil) async throws {
        guard let batch = projectBatches.first(where:{ $0.id == query.batchID }) else { throw CodingError.superseded }
        try await openBatch(batch,original:original)
        pendingLocation = query
        guard coding.session?.batchID == batch.id, coding.sheetTables.contains(where:{ $0.sheetName == query.sheetName &&
            $0.rows.contains(where:{ $0.originalRowNumber == query.originalRowNumber }) }) else {
            throw CodingError.invalidDecision("请重新关联该批次的原文件以定位质疑。")
        }
        coding.consistencyFilterGroup = nil
        coding.reviewFilter = .all
        coding.reviewSeveritySubFilter = .all
        coding.targetColumns[query.sheetName] = query.columnIndex
        coding.selectedSheetName = query.sheetName
        coding.showUniqueTerms = false
        coding.tableFilters[query.sheetName] = nil
        coding.tableSearch = ""
        coding.triageFilter = .all
        await coding.refreshTables()
        coding.selectedOriginalRowBySheet[query.sheetName] = query.originalRowNumber
        coding.rowScrollRequest = (query.sheetName,query.originalRowNumber,UUID())
        pendingLocation = nil
    }
}

private extension ProjectStore {
    func recordsIfSelected(_ id:UUID?) throws -> [StudyBatchRecord] { try id.map { try records(for:$0) } ?? [] }
    func queriesIfSelected(_ id:UUID?) throws -> [StudyQueryRecord] { try id.map { try queries(for:$0) } ?? [] }
}

extension AppState {
    /// Shared entry for the project overview, temporary drop zone and confirmed mappings.
    func importWorkbench(_ document:ListingDocument, columns:[ColumnOverride]? = nil,
                         metadata:[ColumnReference]? = nil, groups:[ColumnReference:[Int]] = [:],
                         mode:WorkbenchMode? = nil, cutDate:Date = Date(), label:String = "") async throws {
        guard let reader = activeReader, !isSwitchingRelease, !projectDictionaryMismatch else {
            throw CodingError.invalidDecision("请先载入项目绑定的词典。")
        }
        coding.cancelActiveImportOperation()
        coding.cancelSuggestion()
        let generation = coding.importGeneration, projectTicket = projectGeneration
        let task = Task.detached(priority:.userInitiated) {
            let targets = columns ?? document.defaultCodingSelection()
            if targets.isEmpty, !document.defaultAuditSelection().isEmpty {
                return try AuditEngine(document:document,reader:reader).session
            }
            guard !targets.isEmpty else { throw ListingError.invalidColumn("请选择需要处理的原话列。") }
            let verified = try ListingParser.prepareSelection(document,sheetNames:Set(targets.map(\.sheetName)))
            let listing = try ListingParser.extract(verified,columnOverrides:targets,selectedMetaColumns:metadata)
            return try CodingSession(listing:listing,reader:reader,reviewBindings:groups)
        }
        let session = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
        if let mode { try await session.switchMode(mode,expected:session.revisionToken) }
        let count = await session.summary.totalTerms
        try Task.checkCancellation()
        guard projectGeneration == projectTicket, coding.importGeneration == generation, reader === activeReader else {
            throw CodingError.superseded
        }
        try await saveBeforeSwitchingBatch(to:session.batchID)
        guard projectGeneration == projectTicket, coding.importGeneration == generation, reader === activeReader else {
            throw CodingError.superseded
        }
        try Task.checkCancellation()
        try installCoding(session,count:count)
        try await prepareImportedBatch(session,cutDate:cutDate,label:label)
        guard coding.session === session else { throw CodingError.superseded }
        activeTab = .coding
        await runBatchSuggestions()
    }

    func workbenchCSV(queriesOnly:Bool = false, ids:Set<ReviewRowID>? = nil) async throws -> Data {
        guard let session = coding.session, !isCodingLocked else { throw CodingError.superseded }
        let engine = try await session.makeCodingAudit()
        let data = try await engine.csv(ids:ids ?? Set(engine.rows.map(\.id)),queriesOnly:queriesOnly)
        guard session === coding.session, !isCodingLocked else { throw CodingError.superseded }
        return data
    }

    func recordQueryReply(_ query:StudyQueryRecord, note:String) async throws {
        guard let session = coding.session, session.batchID == query.batchID, let token = coding.revisionToken else {
            throw CodingError.superseded
        }
        try await session.recordReply(to:query.id,note:note,expected:token)
        try await finishRowEdit(session)
        if activeBatch != nil { try await saveActiveBatch() }
    }
}

// MARK: - v2.5 Project Workbench & Layered UX Helpers
extension AppState {
    func workbenchAttentionCount() -> Int {
        if coding.hasActiveSession && (!showingProjectOverview || selectedProject == nil) {
            if workbenchMode == .review {
                let unresolved = coding.sheetTables.reduce(0) { acc, t in
                    acc + t.rows.filter { row in
                        row.reviewStatus == .needsReview || row.reviewStatus == .query
                    }.count
                }
                return unresolved
            }
            return coding.totalAttentionCount()
        }
        if selectedProject != nil {
            let openQueries = projectQueries.filter { $0.status != .resolved }.count
            let latestPending = projectBatches.first?.stats.pending ?? 0
            return openQueries + latestPending
        }
        return coding.totalAttentionCount()
    }

    func saveActiveBatchIfNeeded() async throws {
        guard activeBatch != nil, let session = coding.session else { return }
        let dirty = coding.hasUnsavedHumanEdits || session.unsaved.value
        if dirty {
            try await saveActiveBatch()
        }
    }

    func handleBatchSaveFailure(_ error: Error) {
        coding.diagnosticBanner = (
            title: "批次保存失败，已保留当前工作台内容",
            detail: "\(error.localizedDescription)\n为防止数据丢失，当前会话未关闭、未覆盖。请核对保存版本后重试。",
            severity: .p0
        )
        showToast("保存失败，已保留当前工作台内容", severity: .p0, duration: 3.6)
    }

    func switchProjectSafely(to project: StudyProject?) async {
        if activeBatch != nil {
            do {
                try await saveActiveBatchIfNeeded()
            } catch {
                handleBatchSaveFailure(error)
                return
            }
        }
        do {
            try await selectProject(project)
            showingProjectOverview = (project != nil)
            decisionLibraryScope = (project != nil) ? .project : .global
            if project != nil {
                activeTab = .coding
            }
        } catch {
            showToast(error.localizedDescription, severity: .p1)
        }
    }

    func returnToProjectOverview() async {
        if activeBatch != nil {
            do {
                try await saveActiveBatch()
            } catch {
                handleBatchSaveFailure(error)
                return
            }
        }
        closeCurrentCodingSession()
        showingProjectOverview = true
        try? await refreshProjects()
    }

    func switchToProjectBatch(_ record: StudyBatchRecord) async {
        if activeBatch?.id == record.id {
            showingProjectOverview = false
            activeTab = .coding
            return
        }
        do {
            try await openBatch(record)
            showingProjectOverview = false
            activeTab = .coding
            if coding.sheetTables.isEmpty {
                coding.diagnosticBanner = (
                    title: "已从本地草稿恢复批次",
                    detail: "重新关联与本批次指纹一致的原始 Excel / CSV 文件后，即可查看全部原始临床列并导出保格式 Excel。",
                    severity: .p2
                )
                coding.diagnosticAction = (title: "重新关联原文件…", kind: .bindOriginal)
            } else {
                coding.diagnosticBanner = nil
                coding.diagnosticAction = nil
            }
        } catch is BatchSaveBlocked { return }
        catch {
            coding.diagnosticBanner = (
                title: "无法打开批次「\(record.label)」",
                detail: error.localizedDescription,
                severity: .p1
            )
            if record.dictionary != activeIdentity {
                coding.diagnosticAction = (
                    title: "切回 MedDRA \(record.dictionary.version)",
                    kind: .switchDictionary(version: record.dictionary.version, signature: record.dictionary.sourceSignature)
                )
            }
            showToast(error.localizedDescription, severity: .p1)
        }
    }

    func locateProjectQuery(_ query: StudyQueryRecord) async {
        do {
            try await locateQuery(query)
            showingProjectOverview = false
            activeTab = .coding
            coding.reviewFilter = .all
            coding.reviewSeveritySubFilter = .all
            coding.rowPulseRequest = (query.sheetName, query.originalRowNumber, .p1, UUID())
            pendingBindForLocation = false
            coding.diagnosticBanner = nil
            coding.diagnosticAction = nil
        } catch is BatchSaveBlocked { return }
        catch {
            guard activeBatch?.id == query.batchID else {
                showToast(error.localizedDescription,severity:.p1)
                return
            }
            showingProjectOverview = false
            activeTab = .coding
            pendingBindForLocation = true
            coding.diagnosticBanner = (
                title: "定位质疑需重新关联原文件",
                detail: "待定位：\(query.sheetName) 第 \(query.originalRowNumber) 行。\(error.localizedDescription)",
                severity: .p2
            )
            coding.diagnosticAction = (title: "重新关联原文件…", kind: .bindOriginal)
            showToast("请重新关联原文件以定位该质疑行", severity: .p2, duration: 3.5)
        }
    }

    func bindOriginalFileAndResumeLocation() {
        guard coding.session != nil, !isCodingLocked else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [
            UTType(filenameExtension: "xlsx") ?? .data,
            .commaSeparatedText,
            .tabSeparatedText
        ]
        panel.title = "重新关联原 Excel / CSV 文件"
        panel.message = "请选择与保存批次时完全相同的原始文件，系统将校验文件指纹与列位置。"
        panel.prompt = "关联原文件"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await bindOriginal(url: url)
                coding.lastListingURL = url
                coding.showUniqueTerms = false
                coding.diagnosticBanner = nil
                coding.diagnosticAction = nil
                if let pending = pendingLocation {
                    try await locateQuery(pending)
                    coding.rowPulseRequest = (pending.sheetName, pending.originalRowNumber, .p1, UUID())
                    showToast("已关联原文件并定位至 \(pending.sheetName) 第 \(pending.originalRowNumber) 行", severity: .ok)
                } else {
                    showToast("已成功关联原文件，现可查看全列原表并导出纯临床 Excel", severity: .ok)
                }
                pendingBindForLocation = false
            } catch {
                showToast(error.localizedDescription, severity: .p1)
            }
        }
    }

    @discardableResult
    func saveCodingDecisionToGlobalStore(rowID: String) async throws -> Promotion {
        try await saveCodingDecisionToStore(rowID:rowID,toGlobal:true)
    }

    @discardableResult
    func presentGlobalConflict(_ result: Promotion) -> Promotion {
        if case .conflict = result {
            pendingGlobalConflict = result
            showToast("全局库已有不同编码，请对比确认后再保存。",severity:.p1)
        } else { notifyDecisionStoreChanged() }
        return result
    }

    func confirmGlobalDecision(_ proposed:SavedDecision, replacing existing:SavedDecision) async throws -> Promotion {
        guard let reader = activeReader else { throw CodingError.superseded }
        let result = try await globalDecisionStore.confirmGlobal(proposed,replacing:existing,reader:reader)
        pendingGlobalConflict = nil
        return presentGlobalConflict(result)
    }

    func saveQuickDecision(_ row:CodingRowSummary, toGlobal:Bool) async throws -> Promotion {
        guard let reader = activeReader, let code = row.llt?.code, row.risk != .p0,
              ![SourceKind.nonCurrent,.conflict,.compound].contains(row.sourceKind) else { throw CodingError.superseded }
        let store = toGlobal ? globalDecisionStore : decisionStore
        let result = try await store.saveComparing(domain:row.domain,rawTerm:row.rawTerm,lltCode:code,
                                                   rationale:"快捷编码确认",reader:reader)
        return presentGlobalConflict(result)
    }

    func retryFailedAIBatch() async {
        guard isAIConfigured else { return }
        let failedSet = Set(coding.lastAIBatchFailedIDs)
        guard !failedSet.isEmpty, let session = coding.session, !coding.isSuggesting,
              let reader = activeReader, !isCodingLocked else { return }
        let client = aiClient
        let generation = coding.suggestionGeneration
        let startedAt = Date()
        coding.aiBatchStartedAt = startedAt
        coding.lastAIBatchElapsedSeconds = nil
        coding.isSuggesting = true
        coding.supplementingAI = true
        defer {
            if generation == coding.suggestionGeneration {
                coding.isSuggesting = false
                coding.supplementingAI = false
                coding.aiBatchStartedAt = nil
                coding.suggestionProgress = nil
                coding.supplementTask = nil
            }
        }
        do {
            let retry = Task { [weak self, candidatePipeline] in
                try await session.supplementAI(client, onlyIDs: failedSet, pipeline: candidatePipeline, onBatch: { [weak self] deltas, progress in
                    guard let self, self.coding.session === session,
                          generation == self.coding.suggestionGeneration, self.activeReader === reader else { return }
                    self.coding.applyBatch(deltas, progress, reader: reader)
                })
            }
            coding.supplementTask = retry
            let batch = try await withTaskCancellationHandler(operation: { try await retry.value }, onCancel: { retry.cancel() })
            guard coding.session === session, generation == coding.suggestionGeneration else { return }
            coding.lastAIBatchElapsedSeconds = coding.aiBatchProgress?.elapsedSeconds ?? Date().timeIntervalSince(startedAt)
            await coding.refreshTables()
            coding.recordAIBatchOutcome(batch: batch, eligibleBefore: Array(failedSet))
            lastAIBatch = batch
            showToast(batch.failed == 0 ? "失败项已重试完成" : "仍有 \(batch.failed) 条待重试", severity: batch.failed == 0 ? .ok : .p2)
        } catch is CancellationError {
            return
        } catch {
            showToast(error.localizedDescription, severity: .p1)
        }
    }

    func locateTermIDInActiveTable(_ termID: String, severity: SeverityLevel = .p2) {
        coding.revealTerm(termID, severity: severity)
    }
}

extension CodingState {
    /// Prefer a visible occurrence. Hidden positions may only be selected after the table query admits them.
    func revealTerm(_ id: String, severity: SeverityLevel) {
        guard let session, rowSummaries.contains(where: { $0.id == id }) else { return }
        if !rowMode {
            if !activeUniqueRows().contains(where: { $0.id == id }) { uniqueSheetScope = nil }
            if !isVisible(id) || !filteredUniqueRows().contains(where: { $0.id == id }) {
                clearExtraFilters()
                codingTypeFilter = nil
                triageFilter = .all
            }
            guard isVisible(id) else { return }
            selectedTermID = id
            selectedRowIDs = [id]
            pendingScrollRowID = id
            return
        }
        let target = selectedTable.flatMap { table in
            table.rows.contains { $0.coding?.id == id } ? table : nil
        } ?? sheetTables.first { $0.rows.contains { $0.coding?.id == id } }
        guard let target else {
            // The term may belong to another verbatim column in the same sheet.
            guard let occurrence = effectiveRows.first(where: { $0.row.id == id })?.occurrence else { return }
            selectedSheetName = occurrence.sheet
            targetColumns[occurrence.sheet] = occurrence.column
            tableRefresh?.cancel()
            tableRefresh = Task { [weak self] in
                await self?.refreshTables()
                guard let self, !Task.isCancelled, self.session === session, self.rowMode,
                      self.selectedSheetName == occurrence.sheet, self.targetColumnIndex == occurrence.column,
                      self.selectedTable?.rows.contains(where: { $0.coding?.id == id }) == true else { return }
                self.revealTerm(id, severity: severity)
            }
            return
        }
        let name = target.sheetName
        selectedSheetName = name
        guard let table = selectedTable else { return }
        func visibleMatch() -> SheetRowHandle? {
            visibleIndices().first(where: { table.rows[$0].coding?.id == id }).map { table.rows[$0] }
        }
        if visibleMatch() == nil || !isVisible(id) {
            if drillTermID != nil && drillTermID != id { drillTermID = nil; drilldownReturnState = nil }
            clearExtraFilters()
            codingTypeFilter = nil
            tableFilters[name] = nil
            if visibleMatch() == nil {
                triageFilter = .all
                consistencyFilterGroup = nil
                reviewFilter = .all
                reviewSeveritySubFilter = .all
            }
            tableRevision &+= 1
        }
        guard let row = visibleMatch(), isVisible(id) else { return }
        let number = row.originalRowNumber
        selectedOriginalRowBySheet[name] = number
        selectedOriginalRowsBySheet[name] = [number]
        selectedTermID = id
        selectedRowIDs = [id]
        rowScrollRequest = (name, number, UUID())
        rowPulseRequest = (name, number, severity, UUID())
    }

    func recordAIBatchOutcome(batch: AIBatchResult, eligibleBefore: [String]) {
        let suggestions = Set(uniqueRows.filter { $0.sourceKind == .aiSuggestion }.map(\.id))
        lastAIBatchAttentionIDs = eligibleBefore.filter(suggestions.contains)
        lastAIBatchFailedIDs = batch.failedIDs
        lastAIBatchSkippedIDs = batch.skippedIDs
    }
}
