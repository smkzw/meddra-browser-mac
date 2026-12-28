import Foundation
import MedDRACore
import SwiftUI

enum AppAppearance: String, CaseIterable, Codable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    var iconName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
        }
    }
}

enum TermLanguage: String, CaseIterable, Codable, Identifiable {
    case bilingual, zh, en
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .bilingual: return "双语"
        case .zh: return "中文"
        case .en: return "英文"
        }
    }
}

enum WorkspaceTab: String, CaseIterable, Identifiable {
    case search, quickCode, coding, audit, decisions, settings
    var id: String { rawValue }
    static var primaryTabs: [WorkspaceTab] { [.search, .quickCode, .coding, .decisions] }
    var labelZh: String {
        switch self {
        case .search: return "词典查阅"
        case .quickCode: return "快捷编码"
        case .coding, .audit: return "项目工作台"
        case .decisions: return "决策库"
        case .settings: return "设置"
        }
    }
    var iconName: String {
        switch self {
        case .search: return "magnifyingglass"
        case .quickCode: return "bolt.fill"
        case .coding, .audit: return "tablecells"
        case .decisions: return "bookmark.square"
        case .settings: return "gearshape"
        }
    }
    var shortcutLabel: String {
        switch self {
        case .search: return "⌘1"
        case .quickCode: return "⌘2"
        case .coding: return "⌘3"
        case .decisions: return "⌘4"
        case .settings: return "⌘,"
        case .audit: return ""
        }
    }
}

enum ProjectOverviewTab: String, CaseIterable, Identifiable {
    case batches, queries, exports
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .batches: return "切库批次"
        case .queries: return "项目质疑台账"
        case .exports: return "导出历史"
        }
    }
}

enum DecisionLibraryScope: String, CaseIterable, Identifiable {
    case project, global
    var id: String { rawValue }
}

enum ReviewTriageFilter: String, CaseIterable, Identifiable {
    case all, consistent, needsReview, query, resolved
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .all: return "全部"
        case .consistent: return "核查一致"
        case .needsReview: return "建议复核"
        case .query: return "待质疑"
        case .resolved: return "已处置"
        }
    }
}

enum ReviewSeveritySubFilter: String, CaseIterable, Identifiable {
    case all, critical, major, minor, candidateDifference
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .all: return "全部建议"
        case .critical: return "严重异常（错码/非现行）"
        case .major: return "重点复核（语义/漏拆）"
        case .minor: return "一般提示（歧义/仅PT）"
        case .candidateDifference: return "候选差异"
        }
    }
}

enum LookupSubTab: String, CaseIterable, Identifiable {
    case search, tree, smq
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .search: return "智能检索"
        case .tree: return "5 级树"
        case .smq: return "SMQ"
        }
    }
}

enum CodingStatusGroupFilter: String, CaseIterable, Identifiable {
    case all, attention, matched, adjusted, queryOrIgnored
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .all: return "全部"
        case .attention: return "需关注"
        case .matched: return "已匹配"
        case .adjusted: return "已调整"
        case .queryOrIgnored: return "待质疑·忽略"
        }
    }
    func matches(_ status: CodingStatus) -> Bool {
        switch self {
        case .all: return true
        case .attention: return status == .attention
        case .matched: return status == .matched
        case .adjusted: return status == .adjusted
        case .queryOrIgnored: return status == .query || status == .ignored
        }
    }
}

/// v2.4 three-bucket clinical triage filter (plus conditional adjusted & AI sub-drilldowns).
enum CodingTriageFilter: String, CaseIterable, Identifiable {
    case all
    case localConfirmed
    #if INTERNAL_DGX
    case fastPass
    #endif
    case aiAssisted
    case manualAttention
    case manualAdjusted
    case aiPendingOnly
    case aiMatchedOnly
    case aiSuggestionOnly

    var id: String { rawValue }

    var labelZh: String {
        switch self {
        case .all: return "全部"
        case .localConfirmed: return "免 AI · 本地确定"
        #if INTERNAL_DGX
        case .fastPass: return "快速初判"
        #endif
        case .aiAssisted: return "AI 辅助辨析"
        case .manualAttention: return "需人工关注 / 质疑"
        case .manualAdjusted: return "已人工确认"
        case .aiPendingOnly: return "待 AI 辨析"
        case .aiMatchedOnly: return "AI 已确定"
        case .aiSuggestionOnly: return "建议复核"
        }
    }

    var buckets: Set<CodingTriageBucket> {
        switch self {
        case .all: return []
        case .localConfirmed: return [.localConfirmed]
        #if INTERNAL_DGX
        case .fastPass: return [.aiMatched]
        #endif
        case .aiAssisted: return [.aiPending, .aiMatched, .aiSuggestion]
        case .manualAttention: return [.manualAttention]
        case .manualAdjusted: return [.manualAdjusted]
        case .aiPendingOnly: return [.aiPending]
        case .aiMatchedOnly: return [.aiMatched]
        case .aiSuggestionOnly: return [.aiSuggestion]
        }
    }

    var isSubFilter: Bool {
        switch self {
        case .aiPendingOnly, .aiMatchedOnly, .aiSuggestionOnly: return true
        default: return false
        }
    }
}

enum AuditViewMode: String, CaseIterable, Identifiable {
    case rowCheck, consistency, cutoffDiff
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .rowCheck: return "逐行核查"
        case .consistency: return "一致性核查"
        case .cutoffDiff: return "切库对比"
        }
    }
}

enum AuditRiskFilter: String, CaseIterable, Identifiable {
    case all, actionable, p0, p1, p2, ok
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .all: return "全部"
        case .actionable: return "需处理"
        case .p0: return "严重异常（错码/非现行）"
        case .p1: return "重点复核（语义/漏拆）"
        case .p2: return "一般提示（歧义/仅PT）"
        case .ok: return "核查一致"
        }
    }
}

enum BrowseSubMode: String, CaseIterable, Identifiable {
    case tree, smq
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .tree: return "SOC 5 级树"
        case .smq: return "SMQ 列表"
        }
    }
}

enum SearchMode: String, CaseIterable, Identifiable {
    case clinical, advanced
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .clinical: return "临床智能检索"
        case .advanced: return "布尔高级搜索"
        }
    }
}

enum BinHistoryTab: String, CaseIterable, Identifiable {
    case bin, history
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .bin: return "收藏夹"
        case .history: return "操作历史"
        }
    }
}

enum ActiveRootSheet: String, Identifiable {
    case commandPalette, binAndHistory, settings
    var id: String { rawValue }
}

enum SettingsSectionTab: String, CaseIterable, Identifiable {
    case dictionary, ai, appearance, rules, privacy
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .dictionary: return "词典目录"
        case .ai: return "AI 辅助"
        case .appearance: return "外观与快捷键"
        case .rules: return "临床规则"
        case .privacy: return "关于与隐私"
        }
    }
    var icon: String {
        switch self {
        case .dictionary: return "books.vertical"
        case .ai: return "sparkles"
        case .appearance: return "paintbrush"
        case .rules: return "checklist"
        case .privacy: return "lock.shield"
        }
    }
}

enum BrowseGridViewMode: String, CaseIterable, Codable, Identifiable {
    case grid, list
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .grid: return "网格"
        case .list: return "列表"
        }
    }
    var iconName: String {
        switch self {
        case .grid: return "square.grid.2x2"
        case .list: return "list.bullet"
        }
    }
}

enum CodingStatusFilter: String, CaseIterable, Identifiable {
    case all, pending, accepted, modified, rejected, querySplit, warningsOrCompound
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .all: return "全部"
        case .pending: return "需关注"
        case .accepted: return "人工接受"
        case .modified: return "人工改码"
        case .rejected: return "人工拒绝"
        case .querySplit: return "待质疑/拆分"
        case .warningsOrCompound: return "含警示/复合"
        }
    }
    var coreState: ReviewState? {
        switch self {
        case .pending: return .pending
        case .accepted: return .accepted
        case .modified: return .modified
        case .rejected: return .rejected
        case .querySplit: return .querySplit
        case .all, .warningsOrCompound: return nil
        }
    }
}

enum CodingRiskFilter: String, CaseIterable, Identifiable {
    case all, compound, crossSOC, nonCurrent, ambiguous, eligibleExact
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .all: return "全部风险"
        case .compound: return "复合不良事件"
        case .crossSOC: return "跨 SOC 警示"
        case .nonCurrent: return "非现行 LLT"
        case .ambiguous: return "歧义 / 过度编码"
        case .eligibleExact: return "可精确匹配"
        }
    }
}

enum CodingSortColumn: String, CaseIterable, Identifiable {
    case source, state, rawTerm, codingType, occurrenceCount, score, primarySOC
    var id: String { rawValue }
    var labelZh: String {
        switch self {
        case .source: return "源表顺序"
        case .state: return "状态"
        case .rawTerm: return "原始表述"
        case .codingType: return "类型"
        case .occurrenceCount: return "频次"
        case .score: return "分值"
        case .primarySOC: return "主 SOC"
        }
    }
}

struct CodingColumnWidths: Codable, Equatable {
    var status: Double = 88
    var verbatim: Double = 165
    var type: Double = 46
    var llt: Double = 240
    var reason: Double = 155
    var actions: Double = 168

    mutating func clamp() {
        status = min(max(status, 80), 150)
        verbatim = min(max(verbatim, 150), 420)
        type = min(max(type, 44), 90)
        llt = min(max(llt, 220), 520)
        reason = min(max(reason, 140), 360)
        actions = min(max(actions, 148), 240)
    }
}

enum InspectorSelection: Equatable {
    case term(MedDRATerm)
    case smq(UInt32)
}

/// Non-sensitive bookmarked dictionary term or SMQ code only. Zero subject data.
struct PinnedItem: Codable, Identifiable, Equatable {
    let id: String
    let code: UInt32
    let isSMQ: Bool
    let levelRaw: UInt32
    let zh: String
    let en: String
    let addedAt: Date
    var groupTag: String? = nil

    var level: TermLevel? { isSMQ ? nil : TermLevel(rawValue: levelRaw) }
    var shortBadge: String { isSMQ ? "SMQ" : (level?.shortCode ?? "PT") }

    init(term: MedDRATerm) {
        self.id = "term:\(term.id)"
        self.code = term.code
        self.isSMQ = false
        self.levelRaw = term.level.rawValue
        self.zh = term.zh
        self.en = term.en
        self.addedAt = Date()
    }

    init(smq: SMQ) {
        self.id = "smq:\(smq.code)"
        self.code = smq.code
        self.isSMQ = true
        self.levelRaw = 99
        self.zh = smq.zh
        self.en = smq.en
        self.addedAt = Date()
    }

    func displayName(language: TermLanguage) -> String {
        switch language {
        case .bilingual:
            if !zh.isEmpty && !en.isEmpty { return "\(zh) / \(en)" }
            return zh.isEmpty ? en : zh
        case .zh:
            return zh.isEmpty ? en : zh
        case .en:
            return en.isEmpty ? zh : en
        }
    }
}

/// Serializable snapshot of a Boolean advanced search query for in-memory session history.
struct AdvancedSearchPayload: Codable, Equatable {
    let firstText: String
    let firstOpKey: String
    let boolOpKey: String
    let secondText: String
    let secondOpKey: String

    init(firstText: String, firstOp: TextOperator, boolOp: BooleanOperator, secondText: String, secondOp: TextOperator) {
        self.firstText = firstText
        self.firstOpKey = Self.key(for: firstOp)
        self.boolOpKey = Self.key(for: boolOp)
        self.secondText = secondText
        self.secondOpKey = Self.key(for: secondOp)
    }

    var firstOp: TextOperator { Self.textOperator(for: firstOpKey) }
    var boolOp: BooleanOperator { Self.booleanOperator(for: boolOpKey) }
    var secondOp: TextOperator { Self.textOperator(for: secondOpKey) }

    private static func key(for op: TextOperator) -> String {
        switch op {
        case .contains: return "contains"
        case .exact: return "exact"
        case .begins: return "begins"
        case .ends: return "ends"
        @unknown default: return "contains"
        }
    }

    private static func textOperator(for key: String) -> TextOperator {
        switch key {
        case "exact": return .exact
        case "begins": return .begins
        case "ends": return .ends
        default: return .contains
        }
    }

    private static func key(for op: BooleanOperator) -> String {
        switch op {
        case .and: return "and"
        case .or: return "or"
        case .not: return "not"
        @unknown default: return "and"
        }
    }

    private static func booleanOperator(for key: String) -> BooleanOperator {
        switch key {
        case "or": return .or
        case "not": return .not
        default: return .and
        }
    }
}

/// Non-sensitive dictionary navigation/search history only. Max 100 items.
struct HistoryItem: Codable, Identifiable, Equatable {
    enum Kind: String, Codable {
        case search, term, smq
        var labelZh: String {
            switch self {
            case .search: return "检索"
            case .term: return "术语"
            case .smq: return "SMQ"
            }
        }
    }

    let id: UUID
    let kind: Kind
    let title: String
    let subtitle: String
    let code: UInt32?
    let levelRaw: UInt32?
    let advancedPayload: AdvancedSearchPayload?
    let timestamp: Date

    init(
        kind: Kind,
        title: String,
        subtitle: String,
        code: UInt32? = nil,
        levelRaw: UInt32? = nil,
        advancedPayload: AdvancedSearchPayload? = nil
    ) {
        self.id = UUID()
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.code = code
        self.levelRaw = levelRaw
        self.advancedPayload = advancedPayload
        self.timestamp = Date()
    }
}

struct ToastMessage: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let severity: SeverityLevel
}

struct StoredPreferences: Codable {
    var aiEnabledExplicit: Bool?
    #if INTERNAL_DGX
    var enableFastTriage: Bool?
    #endif
    var endpointID: EndpointID = .cms
    var modelID = LLMPreset.cmsModel
    var effortByModel = [String:String]()
    var customBaseURL = "", customModel = ""
    var rootPaths: [String] = []
    var lastSelectedVersion: String?
    var appearance: AppAppearance = .system
    var language: TermLanguage = .bilingual
    var inspectorWidth: Double = 380
    var codingInspectorWidth: Double = 360
    var browseSidebarWidth: Double = 276
    var browseGridViewMode: BrowseGridViewMode = .grid
    var showBrowseSidebar: Bool = true
    var showInspector: Bool = true
    var codingColumnWidths: CodingColumnWidths = CodingColumnWidths()
    var pinnedItems: [PinnedItem] = []
    /// Retained only for decoding compatibility; never persisted on save (privacy hardening).
    var historyItems: [HistoryItem] = []

    enum CodingKeys: String, CodingKey {
        case rootPaths, lastSelectedVersion, appearance, language
        case inspectorWidth, codingInspectorWidth, browseSidebarWidth, browseGridViewMode
        case showBrowseSidebar, showInspector, codingColumnWidths
        case pinnedItems, historyItems
        #if INTERNAL_DGX
        case aiEnabledExplicit, enableFastTriage, endpointID, modelID, effortByModel, customBaseURL, customModel
        #else
        case aiEnabledExplicit, endpointID, modelID, effortByModel, customBaseURL, customModel
        #endif
    }

    init() {}

    init(
        rootPaths: [String] = [],
        lastSelectedVersion: String? = nil,
        appearance: AppAppearance = .system,
        language: TermLanguage = .bilingual,
        inspectorWidth: Double = 380,
        codingInspectorWidth: Double = 360,
        browseSidebarWidth: Double = 276,
        browseGridViewMode: BrowseGridViewMode = .grid,
        showBrowseSidebar: Bool = true,
        showInspector: Bool = true,
        codingColumnWidths: CodingColumnWidths = CodingColumnWidths(),
        pinnedItems: [PinnedItem] = [],
        historyItems: [HistoryItem] = []
    ) {
        self.rootPaths = rootPaths
        self.lastSelectedVersion = lastSelectedVersion
        self.appearance = appearance
        self.language = language
        self.inspectorWidth = inspectorWidth
        self.codingInspectorWidth = codingInspectorWidth
        self.browseSidebarWidth = browseSidebarWidth
        self.browseGridViewMode = browseGridViewMode
        self.showBrowseSidebar = showBrowseSidebar
        self.showInspector = showInspector
        self.codingColumnWidths = codingColumnWidths
        self.pinnedItems = pinnedItems
        self.historyItems = historyItems
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        #if INTERNAL_DGX
        enableFastTriage = try c.decodeIfPresent(Bool.self, forKey:.enableFastTriage)
        #endif
        aiEnabledExplicit = try c.decodeIfPresent(Bool.self, forKey:.aiEnabledExplicit)
        endpointID = (try? c.decode(EndpointID.self,forKey:.endpointID)) ?? .cms
        #if INTERNAL_DGX
        let savedModel = try? c.decode(String.self,forKey:.modelID)
        modelID = endpointID == .cms ? LLMPreset.cmsModel : DGXModel.find(savedModel ?? "")?.id ?? LLMPreset.dgx.model
        #endif
        effortByModel = try c.decodeIfPresent([String:String].self,forKey:.effortByModel) ?? [:]
        if let old = effortByModel[LLMPreset.cmsModel] { effortByModel[LLMPreset.cmsModel] = LLMPreset.cmsEffort(old) }
        if effortByModel["qwen"] == "off" { effortByModel["qwen"] = "none" }
        for id in ["deepseek", "deepseek-x"] where effortByModel[id] == "max" { effortByModel[id] = "xhigh" }
        customBaseURL = try c.decodeIfPresent(String.self,forKey:.customBaseURL) ?? ""
        customModel = try c.decodeIfPresent(String.self,forKey:.customModel) ?? ""
        if endpointID == .custom { modelID = customModel }
        rootPaths = try c.decodeIfPresent([String].self, forKey: .rootPaths) ?? []
        lastSelectedVersion = try c.decodeIfPresent(String.self, forKey: .lastSelectedVersion)
        appearance = try c.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? .system
        language = try c.decodeIfPresent(TermLanguage.self, forKey: .language) ?? .bilingual
        inspectorWidth = try c.decodeIfPresent(Double.self, forKey: .inspectorWidth) ?? 380
        codingInspectorWidth = try c.decodeIfPresent(Double.self, forKey: .codingInspectorWidth) ?? 360
        browseSidebarWidth = try c.decodeIfPresent(Double.self, forKey: .browseSidebarWidth) ?? 276
        browseGridViewMode = try c.decodeIfPresent(BrowseGridViewMode.self, forKey: .browseGridViewMode) ?? .grid
        showBrowseSidebar = try c.decodeIfPresent(Bool.self, forKey: .showBrowseSidebar) ?? true
        showInspector = try c.decodeIfPresent(Bool.self, forKey: .showInspector) ?? true
        var widths = try c.decodeIfPresent(CodingColumnWidths.self, forKey: .codingColumnWidths) ?? CodingColumnWidths()
        widths.clamp()
        codingColumnWidths = widths
        pinnedItems = try c.decodeIfPresent([PinnedItem].self, forKey: .pinnedItems) ?? []
        historyItems = [] // Drop any legacy persisted search queries on load.
    }
}

/// Stores ONLY non-sensitive UI preferences & dictionary bookmarks.
/// Never persists Data Listing data, subject records, coding decisions, or free-text search history.
final class PreferencesStore {
    private let key = "com.meddrabrowser.preferences.v1"
    let ephemeral: Bool

    init(ephemeral: Bool = ProcessInfo.processInfo.environment["MEDDRA_EPHEMERAL_PREFS"] == "1") {
        self.ephemeral = ephemeral
    }

    func load() -> StoredPreferences {
        guard !ephemeral,
              let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(StoredPreferences.self, from: data) else {
            return StoredPreferences()
        }
        return decoded
    }

    func save(_ prefs: StoredPreferences) {
        guard !ephemeral else { return }
        var sanitized = prefs
        sanitized.historyItems = []
        if let encoded = try? JSONEncoder().encode(sanitized) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
}
