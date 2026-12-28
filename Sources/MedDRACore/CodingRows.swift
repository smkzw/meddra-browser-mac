import Foundation

public enum CodingScope: Sendable {
    case all
    case domain(CodingType)
    case ids(Set<String>)
    case positions(Set<OccurrenceKey>, expected: CodingRevision? = nil)
    func contains(_ term: ListingTerm) -> Bool {
        switch self {
        case .all: return true
        case .domain(let domain): return domain == term.codingType
        case .ids(let ids): return ids.contains(term.id)
        case .positions(let keys, _): return term.occurrences.contains { keys.contains(OccurrenceKey($0)) }
        }
    }
}

public enum CodingStatus: String, Sendable, CaseIterable {
    case matched = "已匹配"
    case attention = "需关注"
    case adjusted = "已调整"
    case query = "待质疑"
    case ignored = "已忽略"
    public enum Group: Sendable { case matched, attention, adjusted, queryOrIgnored }
    public var group: Group {
        switch self {
        case .matched: return .matched
        case .attention: return .attention
        case .adjusted: return .adjusted
        case .query, .ignored: return .queryOrIgnored
        }
    }
    public var exportable: Bool { self == .matched || self == .adjusted }
}

public struct CodingName: Sendable, Equatable {
    public let code: UInt32, primary: String, secondary: String
    init(_ term: MedDRATerm) {
        code = term.code
        primary = term.zh.isEmpty ? term.en : term.zh
        secondary = term.zh.isEmpty ? "" : term.en
    }
}
public enum SourceKind: Sendable, Equatable {
    case local, unmatched, nonCurrent, conflict, compound, ambiguous, saved, inherited, manual, aiMatch, aiSuggestion
}
public struct AIBatchResult: Sendable {
    public static let unconfigured = AIBatchResult(requiresConfiguration: true)
    public internal(set) var requiresConfiguration = false
    public internal(set) var metrics = BatchMetrics()
    public internal(set) var diagnostic: String?
    public internal(set) var matched = 0, attention = 0
    public internal(set) var failedIDs = [String](), skippedIDs = [String]()
    public var failed: Int { failedIDs.count }
    public var skipped: Int { skippedIDs.count }
    public internal(set) var firstError:String?
    public var message:String {
        if requiresConfiguration { return "未配置 AI · 仅本地词典匹配" }
        return "AI 匹配 \(matched) 条，待核 \(attention) 条，跳过 \(skipped) 条，失败 \(failed) 条" + (firstError.map { "。"+$0 } ?? "")
    }
}
public struct CodingRowSummary: Identifiable, Equatable, Sendable {
    public let id: String, domain: CodingType, rawTerm: String, occurrenceCount: Int
    public let sourceKind: SourceKind, reasonKind: MatchReasonKind?
    public let status: CodingStatus, risk: CodingRisk, source: String
    public let llt: CodingName?, pt: CodingName?, soc: CodingName?
    public let sameNameCodes: [UInt32], samePTDuplicateCount: Int
    public var sameNameCount: Int { sameNameCodes.count }
    public let change: CodingDiffCategory?
}
public struct CodingRowDetail: Sendable {
    public let summary: CodingRowSummary, item: CodingItem
    public let ai: AIRecommendation?
    public let paths: [HierarchyPath], smqs: [SMQMembershipSummary]
}
public struct CodingRowDelta: Sendable {
    public let row: CodingRowSummary, index: Int, domainIndex: Int, revision: UInt64
    public let decision: CodingDecision, summary: CodingSummary
    public let counts: [CodingStatus: Int]
}
