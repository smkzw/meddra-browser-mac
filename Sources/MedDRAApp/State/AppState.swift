import AppKit
import Foundation
import MedDRACore
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct UITermPage {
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
    var selectedTermID: String?
    var isSearching: Bool = false
    var elapsedMs: Double = 0
    var socChoices: [MedDRATerm] = []

    @ObservationIgnored var searchTask: Task<Void, Never>?

    var displayedTerms: [MedDRATerm] {
        switch mode {
        case .clinical: return response?.hits.map(\.term) ?? []
        case .advanced: return advancedHits
        }
    }

    func cancel() {
        searchTask?.cancel()
        searchTask = nil
    }
}

// MARK: - Browse Workspace State (5-level official tree + SMQ list)
@MainActor
@Observable
final class BrowseState {
    var subMode: BrowseSubMode = .tree
    var includeNonCurrent: Bool = false
    var roots: [MedDRATerm] = []
    var expandedNodeIDs: Set<String> = []
    var childrenPages: [String: UITermPage] = [:]
    var loadingNodeIDs: Set<String> = []
    var selectedTreeTerm: MedDRATerm?

    // Center drill-down grid
    var breadcrumb: [MedDRATerm] = []
    var gridPage: UITermPage?
    var gridOffset: Int = 0
    let pageSize: Int = 50

    // SMQ browsing
    var smqQuery: String = ""
    var smqList: [SMQ] = []
    var selectedSMQ: SMQ?
    var smqScopeFilter: Int? = nil
    var smqCategoryFilter: String? = nil
    var smqMembersPage: SMQMemberPage?
    var smqMembersOffset: Int = 0
    var isLoadingSMQ: Bool = false

    @ObservationIgnored private var smqTask: Task<Void, Never>?

    /// Strictly clears all tree expansion/pagination caches and breadcrumb stack on dictionary switch.
    func resetForDictionaryChange(reader: Mdx2Reader) {
        smqTask?.cancel()
        expandedNodeIDs.removeAll()
        childrenPages.removeAll()
        loadingNodeIDs.removeAll()
        selectedTreeTerm = nil
        breadcrumb.removeAll()
        gridOffset = 0
        selectedSMQ = nil
        smqMembersPage = nil
        smqMembersOffset = 0
        roots = reader.roots()
        gridPage = UITermPage(items: Array(roots.prefix(pageSize)), total: roots.count)
        reloadSMQList(reader: reader)
    }

    func toggleExpand(_ node: MedDRATerm, reader: Mdx2Reader) {
        if expandedNodeIDs.contains(node.id) {
            expandedNodeIDs.remove(node.id)
        } else {
            expandedNodeIDs.insert(node.id)
            if childrenPages[node.id] == nil {
                loadChildren(of: node, offset: 0, reader: reader)
            }
        }
    }

    func loadChildren(of node: MedDRATerm, offset: Int, reader: Mdx2Reader) {
        guard node.level != .llt else { return }
        let includeNC = includeNonCurrent
        let nodeID = node.id
        let size = pageSize
        loadingNodeIDs.insert(nodeID)
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.children(of: node, offset: offset, limit: size, includeNonCurrent: includeNC)
            }.value
            await MainActor.run {
                self.loadingNodeIDs.remove(nodeID)
                if offset == 0 {
                    self.childrenPages[nodeID] = UITermPage(page)
                } else if let existing = self.childrenPages[nodeID] {
                    let existingIDs = Set(existing.items.map(\.id))
                    let appended = page.items.filter { !existingIDs.contains($0.id) }
                    self.childrenPages[nodeID] = UITermPage(items: existing.items + appended, total: page.total)
                } else {
                    self.childrenPages[nodeID] = UITermPage(page)
                }
            }
        }
    }

    func navigateToRoot(reader: Mdx2Reader) {
        breadcrumb.removeAll()
        selectedTreeTerm = nil
        gridOffset = 0
        roots = reader.roots()
        gridPage = UITermPage(items: Array(roots.prefix(pageSize)), total: roots.count)
    }

    func drillInto(_ term: MedDRATerm, reader: Mdx2Reader) {
        selectedTreeTerm = term
        if let idx = breadcrumb.firstIndex(where: { $0.id == term.id }) {
            breadcrumb = Array(breadcrumb.prefix(idx + 1))
        } else {
            breadcrumb.append(term)
        }
        gridOffset = 0
        if term.level == .llt {
            gridPage = .empty
            return
        }
        loadGridPage(parent: term, offset: 0, reader: reader)
    }

    func selectFromTree(_ term: MedDRATerm, reader: Mdx2Reader) {
        selectedTreeTerm = term
        if term.level == .soc {
            breadcrumb = [term]
            gridOffset = 0
            loadGridPage(parent: term, offset: 0, reader: reader)
        } else {
            let paths = reader.paths(for: term)
            if let primary = paths.first {
                var chain: [MedDRATerm] = [primary.soc]
                if term.level.rawValue >= TermLevel.hlgt.rawValue { chain.append(primary.hlgt) }
                if term.level.rawValue >= TermLevel.hlt.rawValue { chain.append(primary.hlt) }
                if term.level.rawValue >= TermLevel.pt.rawValue { chain.append(primary.pt) }
                if term.level == .llt { chain.append(term) }
                breadcrumb = chain
            } else {
                breadcrumb = [term]
            }
            gridOffset = 0
            if term.level == .llt {
                gridPage = .empty
            } else {
                loadGridPage(parent: term, offset: 0, reader: reader)
            }
        }
    }

    func loadGridPage(parent: MedDRATerm, offset: Int, reader: Mdx2Reader) {
        let includeNC = includeNonCurrent
        let size = pageSize
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.children(of: parent, offset: offset, limit: size, includeNonCurrent: includeNC)
            }.value
            await MainActor.run {
                self.gridOffset = offset
                self.gridPage = UITermPage(page)
            }
        }
    }

    func refreshAfterNonCurrentToggle(reader: Mdx2Reader) {
        childrenPages.removeAll()
        for nodeID in expandedNodeIDs {
            if let node = findLoadedTerm(id: nodeID, reader: reader) {
                loadChildren(of: node, offset: 0, reader: reader)
            }
        }
        if let parent = breadcrumb.last {
            loadGridPage(parent: parent, offset: 0, reader: reader)
        }
        reloadSMQList(reader: reader)
        if let smq = selectedSMQ {
            loadSMQMembers(code: smq.code, offset: 0, reader: reader)
        }
    }

    private func findLoadedTerm(id: String, reader: Mdx2Reader) -> MedDRATerm? {
        if let r = roots.first(where: { $0.id == id }) { return r }
        for page in childrenPages.values {
            if let hit = page.items.first(where: { $0.id == id }) { return hit }
        }
        let parts = id.split(separator: ":")
        if parts.count == 2, let lvl = UInt32(parts[0]), let code = UInt32(parts[1]), let level = TermLevel(rawValue: lvl) {
            return reader.term(code: code, level: level)
        }
        return nil
    }

    func reloadSMQList(reader: Mdx2Reader) {
        smqTask?.cancel()
        let query = smqQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let includeNC = includeNonCurrent
        isLoadingSMQ = true
        smqTask = Task {
            let list = await Task.detached(priority: .userInitiated) {
                reader.searchSMQ(query, includeNonCurrent: includeNC)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.isLoadingSMQ = false
                self.smqList = list
                if let current = self.selectedSMQ, let updated = list.first(where: { $0.code == current.code }) {
                    self.selectedSMQ = updated
                } else if self.selectedSMQ == nil, let first = list.first {
                    self.selectedSMQ = first
                    self.loadSMQMembers(code: first.code, offset: 0, reader: reader)
                }
            }
        }
    }

    func selectSMQ(_ smq: SMQ, reader: Mdx2Reader) {
        selectedSMQ = smq
        smqMembersOffset = 0
        loadSMQMembers(code: smq.code, offset: 0, reader: reader)
    }

    func loadSMQMembers(code: UInt32, offset: Int, reader: Mdx2Reader) {
        let scope = smqScopeFilter
        let category = smqCategoryFilter
        let includeNC = includeNonCurrent
        let size = pageSize
        Task {
            let page = await Task.detached(priority: .userInitiated) {
                reader.smqMembers(code: code, offset: offset, limit: size, scope: scope, category: category, includeNonCurrent: includeNC)
            }.value
            await MainActor.run {
                self.smqMembersOffset = offset
                self.smqMembersPage = page
            }
        }
    }
}

// MARK: - Batch Coding Workspace State
@MainActor
@Observable
final class CodingState {
    var document: ListingDocument?
    var session: CodingSession?
    var snapshot: CodingSnapshot?
    var hasUnsavedHumanEdits: Bool = false
    var humanEditRevision: UInt64 = 0

    var isImporting: Bool = false
    var isSuggesting: Bool = false
    var suggestionProgress: UISuggestionProgress?

    var filter: CodingFilter = .all
    var tableSearch: String = ""
    var selectedTermID: String?
    var expandedOccurrenceIDs: Set<String> = []

    var showColumnMapper: Bool = false
    var recodeTarget: CodingItem?
    var showBatchAcceptSheet: Bool = false
    var draftMismatch: (mismatch: DraftMismatch, isVersionMismatch: Bool)?
    var lastBatchResult: BatchAcceptanceResult?
    var importError: String?

    @ObservationIgnored var suggestTask: Task<Void, Never>?

    var filteredItems: [CodingItem] {
        guard let items = snapshot?.items else { return [] }
        let q = tableSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            let matchesFilter: Bool
            switch filter {
            case .all: matchesFilter = true
            case .pending: matchesFilter = item.decision.state == .pending
            case .accepted: matchesFilter = item.decision.state == .accepted
            case .modified: matchesFilter = item.decision.state == .modified
            case .rejected: matchesFilter = item.decision.state == .rejected
            case .querySplit: matchesFilter = item.decision.state == .querySplit
            case .warningsOrCompound:
                matchesFilter = item.suggestion?.compoundAlert != nil ||
                    item.suggestion?.hits.contains(where: { $0.clinicalWarning != nil }) == true
            }
            guard matchesFilter else { return false }
            guard !q.isEmpty else { return true }
            if item.term.rawTerm.lowercased().contains(q) { return true }
            if item.term.codingType.rawValue.lowercased().contains(q) { return true }
            if let llt = item.decision.lltCode, String(llt).contains(q) { return true }
            if let hit = item.suggestion?.hits.first {
                if String(hit.term.code).contains(q) || hit.term.zh.lowercased().contains(q) || hit.term.en.lowercased().contains(q) {
                    return true
                }
            }
            return false
        }
    }

    var selectedItem: CodingItem? {
        guard let id = selectedTermID else { return nil }
        return snapshot?.items.first(where: { $0.term.id == id })
    }

    var hasExportableCodedRows: Bool {
        guard let summary = snapshot?.summary else { return false }
        return (summary.accepted + summary.modified) > 0
    }

    func cancelSuggestion() {
        suggestTask?.cancel()
        suggestTask = nil
    }
}

// MARK: - Root Application State
@MainActor
@Observable
final class AppState {
    let library: MedDRALibrary
    let cacheDirectory: URL
    private let prefsStore = PreferencesStore()

    // Dictionary state
    var roots: [URL] = []
    var releases: [MedDRARelease] = []
    var discoveryWarnings: [String] = []
    var selectedRelease: MedDRARelease?
    var activeReader: Mdx2Reader?
    var searchEngine: SearchEngine?
    var isScanning: Bool = false
    var isBuildingIndex: Bool = false
    var buildProgress: UIBuildProgress?
    var buildError: String?
    var cachedVersions: [String] = []
    var cacheDiskBytes: Int64 = 0

    // Shell / UI state
    var activeTab: WorkspaceTab = .search
    var appearance: AppAppearance = .system
    var language: TermLanguage = .bilingual
    var inspectorWidth: Double = 380
    var browseSidebarWidth: Double = 276
    var inspectorSelection: InspectorSelection?
    var inspectorReloadToken: Int = 0

    var showCommandPalette: Bool = false
    var showBinAndHistory: Bool = false
    var binHistoryTab: BinHistoryTab = .bin
    var showSettings: Bool = false
    var focusSearchToken: Int = 0
    var toast: ToastMessage?

    // Non-sensitive bookmarks & history
    var pinnedItems: [PinnedItem] = []
    var historyItems: [HistoryItem] = []

    // Sub-states
    var search = SearchState()
    var browse = BrowseState()
    var coding = CodingState()

    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var didBootstrap = false

    var preferredColorScheme: ColorScheme? { appearance.colorScheme }

    var hasAnyOverlayOpen: Bool {
        showCommandPalette || showBinAndHistory || showSettings || coding.showColumnMapper || coding.recodeTarget != nil || coding.showBatchAcceptSheet || coding.draftMismatch != nil
    }

    init() {
        let envCache = ProcessInfo.processInfo.environment["MEDDRA_CACHE_DIR"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let envCache, !envCache.isEmpty {
            self.cacheDirectory = URL(fileURLWithPath: envCache, isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.cacheDirectory = base.appendingPathComponent("MedDRABrowser", isDirectory: true)
        }
        self.library = MedDRALibrary(cacheDirectory: self.cacheDirectory)

        let stored = prefsStore.load()
        self.roots = stored.rootPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
        self.appearance = stored.appearance
        self.language = stored.language
        self.inspectorWidth = min(max(stored.inspectorWidth, 300), 620)
        self.browseSidebarWidth = min(max(stored.browseSidebarWidth, 220), 420)
        self.pinnedItems = stored.pinnedItems
        self.historyItems = stored.historyItems

        if let envApp = ProcessInfo.processInfo.environment["MEDDRA_APPEARANCE"],
           let parsed = AppAppearance(rawValue: envApp.lowercased()) {
            self.appearance = parsed
        }
        refreshCacheMetrics()
    }

    // MARK: Persistence (non-sensitive only)
    func savePreferences() {
        let prefs = StoredPreferences(
            rootPaths: roots.map(\.path),
            lastSelectedVersion: selectedRelease?.version,
            appearance: appearance,
            language: language,
            inspectorWidth: inspectorWidth,
            browseSidebarWidth: browseSidebarWidth,
            pinnedItems: pinnedItems,
            historyItems: historyItems
        )
        prefsStore.save(prefs)
    }

    // MARK: Toast Feedback
    func showToast(_ message: String, severity: SeverityLevel = .ok) {
        toastTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
            toast = ToastMessage(message: message, severity: severity)
        }
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.4))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(.easeOut(duration: 0.22)) {
                    self.toast = nil
                }
            }
        }
    }

    func copyToPasteboard(_ text: String, toastMessage: String? = nil) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        showToast(toastMessage ?? "已复制：\(text)", severity: .ok)
    }

    func copyActiveCode() {
        if let selection = inspectorSelection {
            switch selection {
            case .term(let term):
                copyToPasteboard(term.codeText, toastMessage: "已复制代码 \(term.codeText)")
            case .smq(let code):
                copyToPasteboard(String(code), toastMessage: "已复制 SMQ 代码 \(code)")
            }
        } else if activeTab == .coding, let item = coding.selectedItem, let code = item.decision.lltCode ?? item.suggestion?.hits.first?.term.code {
            copyToPasteboard(String(code), toastMessage: "已复制 LLT 代码 \(code)")
        }
    }

    // MARK: Bookmarks & History (dictionary metadata only)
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

    func removePinned(id: String) {
        pinnedItems.removeAll(where: { $0.id == id })
        savePreferences()
    }

    func clearPinned() {
        pinnedItems.removeAll()
        savePreferences()
    }

    func recordHistory(kind: HistoryItem.Kind, title: String, subtitle: String, code: UInt32? = nil, levelRaw: UInt32? = nil) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else { return }
        if historyItems.first?.kind == kind && historyItems.first?.title == cleanTitle && historyItems.first?.code == code {
            return
        }
        historyItems.insert(HistoryItem(kind: kind, title: cleanTitle, subtitle: subtitle, code: code, levelRaw: levelRaw), at: 0)
        if historyItems.count > 100 {
            historyItems = Array(historyItems.prefix(100))
        }
        savePreferences()
    }

    func clearHistory() {
        historyItems.removeAll()
        savePreferences()
    }

    // MARK: Inspection Helpers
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

    func openTermInBrowse(_ term: MedDRATerm) {
        guard let reader = activeReader else { return }
        activeTab = .browse
        browse.subMode = .tree
        browse.selectFromTree(term, reader: reader)
        inspect(term: term)
    }

    func openSMQInBrowse(code: UInt32) {
        guard let reader = activeReader else { return }
        activeTab = .browse
        browse.subMode = .smq
        if let smq = reader.smq(code: code, includeNonCurrent: browse.includeNonCurrent) ?? reader.smq(code: code, includeNonCurrent: true) {
            browse.selectSMQ(smq, reader: reader)
            inspect(smq: smq)
        }
    }

    // MARK: Bootstrap & Environment Hooks
    func bootstrapIfNeeded() {
        guard !didBootstrap else { return }
        didBootstrap = true

        let env = ProcessInfo.processInfo.environment
        if let envRoot = env["MEDDRA_SOURCE_ROOT"], !envRoot.isEmpty {
            let url = URL(fileURLWithPath: envRoot, isDirectory: true)
            if !roots.contains(url) {
                roots.insert(url, at: 0)
            }
            Task {
                await scanRoots(autoSelectPreferredVersion: env["MEDDRA_INITIAL_VERSION"])
                await buildTask?.value
                await applyEnvironmentScenario(env)
                if env["MEDDRA_SMOKE_TEST"] == "1", let reader = activeReader {
                    print("MEDDRA_SMOKE_READY version=\(reader.dictionaryVersion) terms=\(reader.count) hits=\(SearchEngine(reader: reader).search("xmz").hits.count)")
                    fflush(stdout)
                }
            }
            return
        }

        if !roots.isEmpty {
            let preferred = prefsStore.load().lastSelectedVersion
            Task {
                await scanRoots(autoSelectPreferredVersion: preferred)
            }
        }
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
                search.selectedTermID = first.id
                inspect(term: first, recordHistoryEntry: false)
            }
        }
        if let mode = env["MEDDRA_INITIAL_BROWSE_MODE"].flatMap(BrowseSubMode.init(rawValue:)) {
            browse.subMode = mode
        }
        if env["MEDDRA_INITIAL_EXPAND_FIRST_SOC"] == "1", let firstSOC = browse.roots.first {
            browse.toggleExpand(firstSOC, reader: reader)
            browse.drillInto(firstSOC, reader: reader)
            inspect(term: firstSOC, recordHistoryEntry: false)
            // Wait briefly for detached child loading
            try? await Task.sleep(for: .milliseconds(350))
            if let firstHLGT = browse.childrenPages[firstSOC.id]?.items.first {
                browse.toggleExpand(firstHLGT, reader: reader)
            }
        }
        if let smqQ = env["MEDDRA_INITIAL_SMQ_QUERY"], !smqQ.isEmpty {
            browse.smqQuery = smqQ
            browse.reloadSMQList(reader: reader)
            try? await Task.sleep(for: .milliseconds(350))
            if let target = browse.smqList.first {
                browse.selectSMQ(target, reader: reader)
                if let firstMemberTerm = reader.smqMembers(code: target.code, offset: 0, limit: 10, includeNonCurrent: false).items.compactMap(\.term).first {
                    inspect(term: firstMemberTerm, recordHistoryEntry: false)
                }
            }
        }
        if let listingPath = env["MEDDRA_INITIAL_LISTING"], !listingPath.isEmpty {
            let url = URL(fileURLWithPath: listingPath)
            await importListing(url: url, openMapperIfNeeded: false)
            if coding.session != nil {
                await runBatchSuggestions()
                if env["MEDDRA_DEMO_CODING_STATES"] == "1" {
                    await applyDemoCodingStates()
                }
            }
        }
    }

    private func applyDemoCodingStates() async {
        guard let session = coding.session, let snap = coding.snapshot else { return }
        _ = try? await session.acceptExactMatches()
        if let modifiedItem = snap.items.first(where: { $0.suggestion?.compoundAlert == nil && $0.suggestion?.hits.first?.isEligibleForExactBatchAccept == false && $0.suggestion?.hits.first?.term.current == true }),
           let hit = modifiedItem.suggestion?.hits.first {
            try? await session.applyDecision(
                termID: modifiedItem.term.id,
                input: DecisionInput(state: .modified, lltCode: hit.term.code, ptCode: hit.term.parentPT, note: "经临床医学核对口语表述，确认编码至此 LLT。")
            )
        }
        if let compoundItem = snap.items.first(where: { $0.suggestion?.compoundAlert != nil }) {
            try? await session.applyDecision(
                termID: compoundItem.term.id,
                input: DecisionInput(state: .querySplit, note: "按 MedDRA PTC 建议向研究者发起质疑并拆分记录。")
            )
            coding.expandedOccurrenceIDs.insert(compoundItem.term.id)
            coding.selectedTermID = compoundItem.term.id
        } else if let first = snap.items.first {
            coding.selectedTermID = first.term.id
            coding.expandedOccurrenceIDs.insert(first.term.id)
        }
        coding.snapshot = await session.snapshot()
        coding.hasUnsavedHumanEdits = true; coding.humanEditRevision += 1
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

    func addRoots(_ urls: [URL]) {
        var added = false
        for url in urls {
            let std = url.standardizedFileURL
            if !roots.contains(std) {
                roots.append(std)
                added = true
            }
        }
        if added { savePreferences() }
        Task { await scanRoots(autoSelectPreferredVersion: selectedRelease?.version) }
    }

    func removeRoot(_ url: URL) {
        roots.removeAll(where: { $0.standardizedFileURL == url.standardizedFileURL })
        savePreferences()
        Task { await scanRoots(autoSelectPreferredVersion: selectedRelease?.version) }
    }

    func scanRoots(autoSelectPreferredVersion: String? = nil) async {
        guard !roots.isEmpty else {
            releases = []
            discoveryWarnings = []
            return
        }
        isScanning = true
        let rootsCopy = roots
        let result = await Task.detached(priority: .userInitiated) {
            try? DictionaryDiscovery.scan(roots: rootsCopy)
        }.value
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

        if let preferred = autoSelectPreferredVersion,
           let matched = releases.first(where: { $0.version == preferred }) {
            selectRelease(matched)
        } else if activeReader == nil {
            if let bilingual = releases.first(where: \.isBilingual) ?? releases.first {
                selectRelease(bilingual)
            }
        } else if let current = selectedRelease,
                  let updated = releases.first(where: { $0.version == current.version && $0.sourceSignature == current.sourceSignature }) {
            selectedRelease = updated
        }
    }

    func selectRelease(_ release: MedDRARelease) {
        buildTask?.cancel()
        search.cancel()
        coding.cancelSuggestion()
        buildError = nil
        selectedRelease = release
        isBuildingIndex = true
        buildProgress = UIBuildProgress(stage: "正在校验词典来源…", fraction: 0.05)

        buildTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reader = try await self.library.release(release) { [weak self] progress in
                    Task { @MainActor in
                        self?.buildProgress = UIBuildProgress(stage: progress.stage, fraction: progress.fraction)
                    }
                }
                guard !Task.isCancelled else { return }
                await self.finishActivating(release: release, reader: reader)
            } catch is CancellationError {
                await MainActor.run {
                    self.isBuildingIndex = false
                    self.buildProgress = nil
                    self.showToast("已取消构建索引", severity: .p2)
                }
            } catch {
                await MainActor.run {
                    self.isBuildingIndex = false
                    self.buildProgress = nil
                    self.buildError = self.friendlyCoreError(error)
                    self.showToast("索引构建失败", severity: .p0)
                }
            }
        }
    }

    func cancelBuild() {
        buildTask?.cancel()
        buildTask = nil
    }

    private func finishActivating(release: MedDRARelease, reader: Mdx2Reader) async {
        activeReader = reader
        searchEngine = SearchEngine(reader: reader)
        isBuildingIndex = false
        buildProgress = nil
        buildError = nil
        search.socChoices = reader.roots()

        // Mandatory contract: notify active CodingSession whenever reader changes
        if let session = coding.session {
            await session.updateActiveDictionary(reader)
            coding.snapshot = await session.snapshot()
        }

        // Mandatory contract: wipe Browse tree cache & breadcrumb stack on version switch
        browse.resetForDictionaryChange(reader: reader)
        inspectorSelection = nil
        inspectorReloadToken += 1

        cachedVersions = await library.cachedVersions
        refreshCacheMetrics()
        savePreferences()

        if !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await performSearchImmediate(query: search.query)
        }
        showToast("已载入 MedDRA \(release.version)\(release.isBilingual ? "（双语）" : "")", severity: .ok)
    }

    func clearMemoryCache() {
        Task {
            await library.clearMemoryCache()
            cachedVersions = await library.cachedVersions
            showToast("已清理内存索引缓存", severity: .ok)
        }
    }

    func rebuildCurrentIndex() {
        guard let release = selectedRelease else { return }
        let key = "v2-\(release.version)-\(release.sourceSignature).mdx2"
        let file = cacheDirectory.appendingPathComponent(key)
        try? FileManager.default.removeItem(at: file)
        Task {
            await library.clearMemoryCache()
            refreshCacheMetrics()
            selectRelease(release)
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
            showToast("已清空磁盘 .mdx2 索引缓存", severity: .ok)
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

    // MARK: Search Execution (150ms debounce + cancel previous Task)
    func scheduleClinicalSearch() {
        search.cancel()
        let raw = search.query
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            search.response = nil
            search.isSearching = false
            search.elapsedMs = 0
            return
        }
        search.searchTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await self.performSearchImmediate(query: trimmed)
        }
    }

    func performSearchImmediate(query: String) async {
        guard let engine = searchEngine else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            search.response = nil
            return
        }
        let opts = search.options
        search.isSearching = true
        let start = CFAbsoluteTimeGetCurrent()
        let resp = await Task.detached(priority: .userInitiated) {
            engine.search(trimmed, options: opts)
        }.value
        let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
        guard !Task.isCancelled else { return }
        search.response = resp
        search.elapsedMs = ms
        search.isSearching = false

        // 8-digit direct code jump selects the exact term cleanly in inspector
        if trimmed.count == 8, trimmed.allSatisfy(\.isNumber), let exact = resp.hits.first(where: { $0.term.codeText == trimmed }) {
            search.selectedTermID = exact.term.id
            inspect(term: exact.term)
        } else if let first = resp.hits.first, search.selectedTermID == nil || !resp.hits.contains(where: { $0.term.id == search.selectedTermID }) {
            search.selectedTermID = first.term.id
            inspect(term: first.term, recordHistoryEntry: false)
        }
        if trimmed.count >= 2 {
            recordHistory(kind: .search, title: trimmed, subtitle: "临床检索 · \(resp.hits.count) 条")
        }
    }

    func runAdvancedSearch() {
        search.cancel()
        guard let engine = searchEngine else { return }
        let first = SearchCondition(search.advFirstText.trimmingCharacters(in: .whitespacesAndNewlines), operation: search.advFirstOp)
        let second = SearchCondition(search.advSecondText.trimmingCharacters(in: .whitespacesAndNewlines), operation: search.advSecondOp)
        guard !first.text.isEmpty || !second.text.isEmpty else {
            showToast("请至少输入一个检索条件", severity: .p2)
            return
        }
        let boolOp = search.advBoolOp
        let opts = search.options
        search.isSearching = true
        let start = CFAbsoluteTimeGetCurrent()
        search.searchTask = Task {
            let terms = await Task.detached(priority: .userInitiated) {
                engine.advanced(first, second, operation: boolOp, options: opts)
            }.value
            let ms = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
            guard !Task.isCancelled else { return }
            self.search.advancedHits = terms
            self.search.elapsedMs = ms
            self.search.isSearching = false
            if let firstTerm = terms.first {
                self.search.selectedTermID = firstTerm.id
                self.inspect(term: firstTerm, recordHistoryEntry: false)
            }
            self.recordHistory(kind: .search, title: "\(first.text) \(boolOp.shortZh) \(second.text)", subtitle: "高级搜索 · \(terms.count) 条")
        }
    }

    func rerunActiveSearch() {
        switch search.mode {
        case .clinical:
            scheduleClinicalSearch()
        case .advanced:
            if !search.advFirstText.isEmpty || !search.advSecondText.isEmpty {
                runAdvancedSearch()
            }
        }
    }

    func moveSelection(delta: Int) {
        switch activeTab {
        case .search:
            let list = search.displayedTerms
            guard !list.isEmpty else { return }
            let currentIdx = list.firstIndex(where: { $0.id == search.selectedTermID }) ?? (delta > 0 ? -1 : 0)
            let nextIdx = min(max(0, currentIdx + delta), list.count - 1)
            let term = list[nextIdx]
            search.selectedTermID = term.id
            inspect(term: term, recordHistoryEntry: false)
        case .coding:
            let list = coding.filteredItems
            guard !list.isEmpty else { return }
            let currentIdx = list.firstIndex(where: { $0.term.id == coding.selectedTermID }) ?? (delta > 0 ? -1 : 0)
            let nextIdx = min(max(0, currentIdx + delta), list.count - 1)
            coding.selectedTermID = list[nextIdx].term.id
        case .browse:
            break
        }
    }

    // MARK: Batch Coding Operations
    func importListingFile() {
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
        panel.title = "导入 Data Listing 文件（仅本地只读解析）"
        panel.prompt = "导入"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await importListing(url: url, openMapperIfNeeded: false) }
        }
    }

    func handleDroppedFile(url: URL) {
        let lower = url.lastPathComponent.lowercased()
        if lower.hasSuffix(".meddra-draft.json") || lower.hasSuffix(".json") {
            Task { await loadDraftPack(url: url) }
        } else {
            activeTab = .coding
            Task { await importListing(url: url, openMapperIfNeeded: false) }
        }
    }

    func importListing(url: URL, openMapperIfNeeded: Bool = false) async {
        guard let reader = activeReader else {
            showToast("请先载入 MedDRA 词典版本", severity: .p2)
            return
        }
        coding.isImporting = true
        coding.importError = nil
        coding.cancelSuggestion()
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let doc = try await Task.detached(priority: .userInitiated) {
                try ListingParser.parse(url: url)
            }.value
            coding.document = doc
            if openMapperIfNeeded || doc.suggestedColumns.isEmpty {
                coding.isImporting = false
                coding.showColumnMapper = true
                if doc.suggestedColumns.isEmpty {
                    showToast("未自动识别到待编码列，请在列映射中手动指定", severity: .p2)
                }
                return
            }
            let extraction = try await Task.detached(priority: .userInitiated) {
                try ListingParser.extract(doc, columnOverrides: doc.suggestedColumns, selectedMetaColumns: doc.suggestedMetaColumns)
            }.value
            let session = try CodingSession(listing: extraction, reader: reader)
            coding.session = session
            coding.snapshot = await session.snapshot()
            coding.expandedOccurrenceIDs.removeAll()
            coding.selectedTermID = coding.snapshot?.items.first?.term.id
            coding.hasUnsavedHumanEdits = false
            coding.lastBatchResult = nil
            coding.isImporting = false
            showToast("已导入 \(extraction.terms.count) 条唯一术语（共 \(extraction.occurrenceCount) 处出现）", severity: .ok)
        } catch {
            coding.isImporting = false
            coding.importError = error.localizedDescription
            showToast("导入失败：\(error.localizedDescription)", severity: .p0)
        }
    }

    func applyColumnMapping(overrides: [ColumnOverride], metaColumns: [ColumnReference]) async {
        guard let doc = coding.document, let reader = activeReader else { return }
        coding.isImporting = true
        coding.cancelSuggestion()
        do {
            let extraction = try await Task.detached(priority: .userInitiated) {
                try ListingParser.extract(doc, columnOverrides: overrides, selectedMetaColumns: metaColumns)
            }.value
            let session = try CodingSession(listing: extraction, reader: reader)
            coding.session = session
            coding.snapshot = await session.snapshot()
            coding.expandedOccurrenceIDs.removeAll()
            coding.selectedTermID = coding.snapshot?.items.first?.term.id
            coding.hasUnsavedHumanEdits = false
            coding.lastBatchResult = nil
            coding.showColumnMapper = false
            coding.isImporting = false
            showToast("列映射已更新：共提取 \(extraction.terms.count) 条唯一术语", severity: .ok)
        } catch {
            coding.isImporting = false
            showToast("重提列映射失败：\(error.localizedDescription)", severity: .p0)
        }
    }

    func runBatchSuggestions() async {
        guard let session = coding.session else { return }
        coding.cancelSuggestion()
        coding.isSuggesting = true
        coding.suggestionProgress = UISuggestionProgress(completed: 0, total: coding.snapshot?.summary.totalTerms ?? 0)
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await session.suggestBatch(chunkSize: 20, candidateLimit: 5) { [weak self] prog in
                    Task { @MainActor in
                        self?.coding.suggestionProgress = UISuggestionProgress(completed: prog.completed, total: prog.total)
                    }
                }
                let snap = await session.snapshot()
                await MainActor.run {
                    self.coding.snapshot = snap
                    self.coding.isSuggesting = false
                    self.coding.suggestionProgress = nil
                    self.showToast("批量编码建议生成完成，请人工核验后决定", severity: .ok)
                }
            } catch is CancellationError {
                let snap = await session.snapshot()
                await MainActor.run {
                    self.coding.snapshot = snap
                    self.coding.isSuggesting = false
                    self.coding.suggestionProgress = nil
                    self.showToast("已取消建议生成，已完成部分已保留", severity: .p2)
                }
            } catch CodingError.superseded {
                await MainActor.run {
                    self.coding.isSuggesting = false
                    self.coding.suggestionProgress = nil
                }
            } catch {
                await MainActor.run {
                    self.coding.isSuggesting = false
                    self.coding.suggestionProgress = nil
                    self.showToast(error.localizedDescription, severity: .p0)
                }
            }
        }
        coding.suggestTask = task
        await task.value
    }

    func applyCodingDecision(termID: String, input: DecisionInput, toastMessage: String? = nil) async -> Bool {
        guard let session = coding.session else { return false }
        do {
            try await session.applyDecision(termID: termID, input: input)
            coding.snapshot = await session.snapshot()
            coding.hasUnsavedHumanEdits = true; coding.humanEditRevision += 1
            if let toastMessage { showToast(toastMessage, severity: .ok) }
            return true
        } catch {
            showToast(error.localizedDescription, severity: .p0)
            return false
        }
    }

    func executeBatchAcceptExact() async {
        guard let session = coding.session else { return }
        do {
            let result = try await session.acceptExactMatches()
            coding.lastBatchResult = result
            coding.snapshot = await session.snapshot()
            if result.acceptedCount > 0 { coding.hasUnsavedHumanEdits = true; coding.humanEditRevision += 1 }
            showToast("批量接受完成：已接受 \(result.acceptedCount) 条，跳过 \(result.skipped.count) 条", severity: result.acceptedCount > 0 ? .ok : .p2)
        } catch {
            showToast(error.localizedDescription, severity: .p0)
        }
    }

    func saveDraftPack() {
        guard let session = coding.session, let snap = coding.snapshot else { return }
        let panel = NSSavePanel()
        let baseName = (snap.sourceFilename as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(baseName)-MedDRA-\(snap.dictionary.version).meddra-draft.json"
        panel.allowedContentTypes = [.json]
        panel.title = "保存受控编码审阅草稿包"
        panel.message = "草稿包不包含未勾选元数据与隐私列；请勿在备注中混入受试者个人信息。"
        if panel.runModal() == .OK, let url = panel.url {
            let uiRevision = coding.humanEditRevision
            Task {
                do {
                    _ = try await session.saveDraftPack(to:url)
                    let dirty = await session.isDirty
                    await MainActor.run {
                        guard self.coding.session === session else { return }
                        self.coding.hasUnsavedHumanEdits = dirty || self.coding.humanEditRevision != uiRevision
                        self.showToast("已保存草稿包：\(url.lastPathComponent)", severity: .ok)
                    }
                } catch {
                    await MainActor.run {
                        self.showToast("保存草稿失败：\(error.localizedDescription)", severity: .p0)
                    }
                }
            }
        }
    }

    func openDraftPack() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        panel.title = "载入审阅草稿包（.meddra-draft.json）"
        if panel.runModal() == .OK, let url = panel.url {
            Task { await loadDraftPack(url: url) }
        }
    }

    func loadDraftPack(url: URL) async {
        guard let reader = activeReader else {
            showToast("请先载入 MedDRA 词典版本", severity: .p2)
            return
        }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            let result = try DraftPack.decodeDraftPack(data, currentRelease: reader.dictionaryVersion, currentSignature: reader.sourceSignature)
            switch result {
            case .ready(let pack):
                let restored = try CodingSession(draft: pack, reader: reader)
                coding.session = restored
                coding.document = nil
                coding.snapshot = await restored.snapshot()
                coding.selectedTermID = coding.snapshot?.items.first?.term.id
                coding.hasUnsavedHumanEdits = false
                activeTab = .coding
                showToast("草稿包已恢复（绑定 MedDRA \(pack.dictionaryVersion)）", severity: .ok)
            case .versionMismatch(let info):
                coding.draftMismatch = (info, true)
                activeTab = .coding
            case .signatureMismatch(let info):
                coding.draftMismatch = (info, false)
                activeTab = .coding
            }
        } catch {
            showToast("载入草稿失败：\(error.localizedDescription)", severity: .p0)
        }
    }

    func restartFromMismatchDraft(_ pack: DraftPack) async {
        guard let reader = activeReader else { return }
        do {
            let session = try CodingSession.restarting(draft: pack, reader: reader)
            coding.session = session
            coding.document = nil
            coding.snapshot = await session.snapshot()
            coding.draftMismatch = nil
            coding.expandedOccurrenceIDs.removeAll()
            coding.selectedTermID = coding.snapshot?.items.first?.term.id
            coding.hasUnsavedHumanEdits = false
            showToast("已保留原话并重置为待审，绑定当前 MedDRA \(reader.dictionaryVersion)", severity: .p3)
        } catch {
            showToast(error.localizedDescription, severity: .p0)
        }
    }

    func exportCodedCSV() {
        guard let session = coding.session, let snap = coding.snapshot else { return }
        let panel = NSSavePanel()
        let baseName = (snap.sourceFilename as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(baseName)-正式编码清单-MedDRA-\(snap.dictionary.version).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.title = "导出正式编码清单 CSV"
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    let data = try await session.exportCodedCSV()
                    try data.write(to: url, options: .atomic)
                    await MainActor.run {
                        self.showToast("已导出正式编码清单：\(url.lastPathComponent)", severity: .ok)
                    }
                } catch {
                    await MainActor.run {
                        self.showToast("导出失败：\(error.localizedDescription)", severity: .p0)
                    }
                }
            }
        }
    }

    func exportExceptionsCSV() {
        guard let session = coding.session, let snap = coding.snapshot else { return }
        let panel = NSSavePanel()
        let baseName = (snap.sourceFilename as NSString).deletingPathExtension
        panel.nameFieldStringValue = "\(baseName)-异常与拆分清单-MedDRA-\(snap.dictionary.version).csv"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.title = "导出异常与复合拆分清单 CSV"
        if panel.runModal() == .OK, let url = panel.url {
            Task {
                do {
                    let data = try await session.exportExceptionsCSV()
                    try data.write(to: url, options: .atomic)
                    await MainActor.run {
                        self.showToast("已导出异常清单：\(url.lastPathComponent)", severity: .ok)
                    }
                } catch {
                    await MainActor.run {
                        self.showToast("导出失败：\(error.localizedDescription)", severity: .p0)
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

    func switchBackToVersion(_ version: String) {
        if let target = releases.first(where: { $0.version == version }) {
            selectRelease(target)
        } else {
            showToast("当前词典目录中未找到 MedDRA \(version)", severity: .p1)
        }
    }

    // MARK: Coding Single-Key Review
    func handleCodingShortcut(_ char: String) {
        guard activeTab == .coding, !hasAnyOverlayOpen, let item = coding.selectedItem else { return }
        switch char.lowercased() {
        case "o":
            if coding.expandedOccurrenceIDs.contains(item.term.id) {
                coding.expandedOccurrenceIDs.remove(item.term.id)
            } else {
                coding.expandedOccurrenceIDs.insert(item.term.id)
            }
        case "a":
            guard item.suggestion?.compoundAlert == nil, let top = item.suggestion?.hits.first(where: { $0.term.level == .llt && $0.term.current }) else {
                showToast("复合事件或无有效 LLT 建议，不能一键接受", severity: .p1)
                return
            }
            Task {
                await applyCodingDecision(
                    termID: item.term.id,
                    input: DecisionInput(state: .accepted, lltCode: top.term.code, ptCode: top.term.parentPT, note: item.decision.note),
                    toastMessage: "已接受 LLT \(top.term.code)"
                )
            }
        case "e":
            coding.recodeTarget = item
        case "r":
            Task {
                await applyCodingDecision(
                    termID: item.term.id,
                    input: DecisionInput(state: .rejected, note: item.decision.note),
                    toastMessage: "已标记人工拒绝"
                )
            }
        case "u":
            Task {
                await applyCodingDecision(
                    termID: item.term.id,
                    input: DecisionInput(state: .pending, note: item.decision.note),
                    toastMessage: "已重置为待人工确认"
                )
            }
        case "d":
            if let code = item.decision.lltCode ?? item.suggestion?.hits.first?.term.code,
               let term = activeReader?.term(code: code, level: .llt) {
                activeTab = .search
                inspect(term: term)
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
