import Foundation
import MedDRACore

/// Unique tree node instance keyed by its full ancestor path, eliminating multi-axial collisions
/// where the same HLT/PT/LLT belongs to multiple SOC branches.
struct TreeNodeInstanceID: Hashable, Sendable {
    let pathKey: String
    let term: MedDRATerm

    init(chain: [MedDRATerm]) {
        self.pathKey = Self.makePathKey(chain: chain)
        self.term = chain[chain.count - 1]
    }

    static func makePathKey(chain: [MedDRATerm]) -> String {
        chain.map { "\($0.level.shortCode.lowercased()):\($0.code)" }.joined(separator: "/")
    }

    static func == (lhs: TreeNodeInstanceID, rhs: TreeNodeInstanceID) -> Bool {
        lhs.pathKey == rhs.pathKey
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(pathKey)
    }
}

/// Flat row model for the official 5-level MedDRA tree. Eliminates recursive AnyView so SwiftUI
/// LazyVStack virtualizes cleanly and ScrollViewReader scrolls precisely to any expanded node.
struct FlattenedTreeRow: Identifiable, Sendable {
    enum Kind: Sendable {
        case node(
            term: MedDRATerm,
            canExpand: Bool,
            isExpanded: Bool,
            isLoading: Bool,
            loadedCount: Int,
            totalCount: Int?
        )
        case loadMore(
            parentPathKey: String,
            parentTerm: MedDRATerm,
            shown: Int,
            total: Int
        )
    }

    let id: String
    let depth: Int
    let chain: [MedDRATerm]
    let kind: Kind

    var term: MedDRATerm? {
        if case .node(let term, _, _, _, _, _) = kind { return term }
        return nil
    }
}

/// Monotonic scroll request token so re-locating the same row still scrolls & flashes cleanly.
struct ScrollRequest: Equatable {
    let targetID: String
    let nonce: UUID
    let flash: Bool

    init(targetID: String, flash: Bool = false) {
        self.targetID = targetID
        self.nonce = UUID()
        self.flash = flash
    }
}

/// Unified navigation target across all three panes and workspaces.
enum NavigationTarget: Equatable {
    case term(MedDRATerm, preferredPath: HierarchyPath? = nil)
    case smq(UInt32)
}

enum NavigationSource {
    case inspectorPath
    case inspectorChild
    case inspectorSMQ
    case locateInTree
    case searchSMQ
    case browseCard
    case browseBreadcrumb
    case browseTree
    case smqMember
    case commandPalette
    case bookmark
    case history
}

/// Cross-workspace & intra-browse return stack entry (⌘[ / ⌘]).
struct NavigationContext: Equatable, Identifiable {
    let id = UUID()
    let tab: WorkspaceTab
    let lookupSubTab: LookupSubTab
    let labelZh: String
    let searchQuery: String?
    let searchSelection: SearchSelection?
    let codingTermID: String?
    let codingDomainFilter: CodingType?
    let codingScrollRowID: String?
    let browseSubMode: BrowseSubMode
    let treePathKey: String?
    let selectedTreeTerm: MedDRATerm?
    let activePathContext: HierarchyPath?
    let smqCode: UInt32?
    let inspectorSelection: InspectorSelection?

    static func == (lhs: NavigationContext, rhs: NavigationContext) -> Bool {
        lhs.id == rhs.id
    }
}

/// Mutually exclusive selection state inside the Search workspace so clicking a compound split
/// candidate or C7 SMQ never leaves a stale highlight on the main result list.
enum SearchSelection: Equatable {
    case hit(termID: String)
    case compoundCandidate(segmentIndex: Int, termID: String)
    case smq(code: UInt32)

    var hitTermID: String? {
        if case .hit(let id) = self { return id }
        return nil
    }
}

/// Scoped editing metadata attached when opening RecodeSheet from Row View or Unique View.
struct RecodeRowScopeContext: Sendable {
    let sheetName: String
    let originalRowNumber: Int
    let matchingCountInSheet: Int
    let existingExceptionCount: Int
    let isCurrentRowException: Bool
    let affectedSheetsSummary: String?
    var expected: CodingRevision? = nil
    var sheets: Set<String> = []
    var column: Int? = nil
}

/// Lightweight target model for RecodeSheet (supports prefilling from compound segment candidates).
struct RecodeTarget: Identifiable {
    let id: String
    let termID: String
    let rawTerm: String
    let codingType: CodingType
    let decision: CodingDecision?
    let initialLLTCode: UInt32?
    let initialNote: String
    let suggestion: SearchResponse?
    let preselectedLLT: MedDRATerm?
    let defaultNotePrefix: String?
    var titleOverride: String? = nil
    var rowScopeContext: RecodeRowScopeContext? = nil
    var onSaveOverride: ((UInt32, UInt32, String) async -> Bool)? = nil

    init(
        termID: String,
        rawTerm: String,
        codingType: CodingType,
        decision: CodingDecision?,
        suggestion: SearchResponse?,
        preselectedLLT: MedDRATerm? = nil,
        defaultNotePrefix: String? = nil,
        initialLLTCode: UInt32? = nil,
        initialNote: String = "",
        titleOverride: String? = nil,
        rowScopeContext: RecodeRowScopeContext? = nil,
        onSaveOverride: ((UInt32, UInt32, String) async -> Bool)? = nil
    ) {
        self.id = rowScopeContext.map { "\(termID)#\($0.sheetName)#\($0.originalRowNumber)#\(preselectedLLT?.code ?? 0)" }
            ?? (preselectedLLT.map { "\(termID)#\($0.code)" } ?? termID)
        self.termID = termID
        self.rawTerm = rawTerm
        self.codingType = codingType
        self.decision = decision
        self.initialLLTCode = initialLLTCode ?? decision?.lltCode
        self.initialNote = decision?.note ?? initialNote
        self.suggestion = suggestion
        self.preselectedLLT = preselectedLLT
        self.defaultNotePrefix = defaultNotePrefix
        self.titleOverride = titleOverride
        self.rowScopeContext = rowScopeContext
        self.onSaveOverride = onSaveOverride
    }
}

/// Draft mismatch payload retaining original file URL for automatic reload after switching versions.
struct DraftMismatchContext: Identifiable {
    let id = UUID()
    let mismatch: DraftMismatch
    let isVersionMismatch: Bool
    let sourceURL: URL
}

/// App-layer paginated occurrences model (avoids calling MedDRACore internal OccurrencePage.init).
struct UIOccurrencePage: Sendable {
    let items: [ListingOccurrence]
    let total: Int
}

/// Precomputed batch coding row display model — zero synchronous reader lookups inside SwiftUI body.
struct CodingRowDisplayModel: Identifiable, Sendable {
    let id: String
    let rawTerm: String
    let codingType: CodingType
    let occurrenceCount: Int
    let decision: CodingDecision
    let displayLLT: MedDRATerm?
    let displayPT: MedDRATerm?
    let displaySOC: PrimarySOC?
    let suggestion: SearchResponse?
    let isCompound: Bool
    let topHit: SearchHit?
    let warningTypes: [ClinicalWarningType]
    let score: Int
    let isEligibleForExact: Bool
    let removedModifiers: [String]
    let coreQuery: String
    let sourceOrder: Int

    var hasWarnings: Bool { isCompound || !warningTypes.isEmpty }
    var isNonCurrent: Bool { warningTypes.contains(.nonCurrentLLT) || (displayLLT?.current == false) }
}

/// Precomputed dictionary terms for historical baseline references — zero synchronous reader lookups in SwiftUI body.
struct CodingDiffDisplayInfo: Sendable {
    let previousLLTTerm: MedDRATerm?
    let previousPTTerm: MedDRATerm?
    let currentPTTerm: MedDRATerm?
}
