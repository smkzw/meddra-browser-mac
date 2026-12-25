import Foundation

public struct DictionaryIdentity: Codable, Equatable, Sendable {
    public let version: String
    public let sourceSignature: String
    public init(reader: Mdx2Reader) { version = reader.dictionaryVersion; sourceSignature = reader.sourceSignature }
}
public enum CodingLockReason: Equatable, Sendable {
    case versionMismatch(expected: String, actual: String)
    case signatureMismatch(expected: String, actual: String)
    public var messageZh: String {
        switch self {
        case .versionMismatch(let expected, let actual): return "本会话绑定 MedDRA \(expected)，当前为 \(actual)；请切回原版本后继续审阅和导出。"
        case .signatureMismatch: return "当前词典索引签名与导入时不一致；请切回原索引或重新生成编码建议。"
        }
    }
}
public enum CodingSessionStatus: Equatable, Sendable { case ready, versionLocked(CodingLockReason) }
public enum CodingError: Error, LocalizedError, Equatable {
    case versionLocked(CodingLockReason), invalidTerm, invalidDecision(String), invalidDraft(String), superseded
    public var errorDescription: String? {
        switch self {
        case .versionLocked(let reason): return reason.messageZh
        case .invalidTerm: return "待编码术语不存在于本会话。"
        case .invalidDecision(let reason), .invalidDraft(let reason): return reason
        case .superseded: return "本次建议任务已被后续任务替代。"
        }
    }
}
public enum ReviewState: String, Codable, CaseIterable, Sendable {
    case pending, accepted, modified, rejected, querySplit
    public var labelZh: String {
        switch self { case .pending: return "待人工确认"; case .accepted: return "人工接受"; case .modified: return "人工改码"; case .rejected: return "人工拒绝"; case .querySplit: return "待质疑/复合拆分" }
    }
}
public struct DecisionInput: Sendable {
    public let state: ReviewState
    public let lltCode: UInt32?
    public let ptCode: UInt32?
    public let note: String
    public init(state: ReviewState, lltCode: UInt32? = nil, ptCode: UInt32? = nil, note: String = "") {
        self.state = state; self.lltCode = lltCode; self.ptCode = ptCode; self.note = note
    }
}
public struct CodingDecision: Codable, Equatable, Sendable {
    public let termID: String
    public let state: ReviewState
    public let lltCode: UInt32?
    public let ptCode: UInt32?
    public let primarySOCCode: UInt32?
    public let note: String
    public let updatedAt: Date
}
public struct CodingItem: Sendable {
    public let term: ListingTerm
    public let suggestion: SearchResponse?
    public let decision: CodingDecision
}
public struct CodingSummary: Sendable {
    public let totalTerms: Int, occurrenceCount: Int, pending: Int, accepted: Int, modified: Int, rejected: Int, querySplit: Int, eligibleExact: Int, withWarnings: Int
}
public struct CodingSnapshot: Sendable {
    public let sourceFilename: String
    public let dictionary: DictionaryIdentity
    public let status: CodingSessionStatus
    public let columnOverrides: [ColumnOverride]
    public let selectedMetaColumns: [ColumnReference]
    public let items: [CodingItem]
    public let summary: CodingSummary
}
public struct SuggestionProgress: Sendable { public let completed: Int; public let total: Int }
public struct AcceptanceSkip: Sendable { public let termID: String; public let reasonZh: String }
public struct BatchAcceptanceResult: Sendable { public let acceptedCount: Int; public let skipped: [AcceptanceSkip] }

public actor CodingSession {
    public let dictionary: DictionaryIdentity
    private let listing: ListingExtraction
    private var reader: Mdx2Reader
    private var decisions: [String: CodingDecision]
    private var suggestions = [String: SearchResponse]()
    private var generation = 0
    private let termsByID: [String: ListingTerm]
    static func now() -> Date { Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 * 1000) / 1000) }
    public init(listing: ListingExtraction, reader: Mdx2Reader) throws {
        try DraftPack.validateListing(listing)
        self.listing = listing; self.reader = reader; dictionary = DictionaryIdentity(reader: reader)
        termsByID = Dictionary(uniqueKeysWithValues: listing.terms.map { ($0.id, $0) })
        let now = Self.now()
        decisions = Dictionary(uniqueKeysWithValues: listing.terms.map {
            ($0.id, CodingDecision(termID: $0.id, state: .pending, lltCode: nil, ptCode: nil, primarySOCCode: nil, note: "", updatedAt: now))
        })
    }
    public init(draft: DraftPack, reader: Mdx2Reader) throws {
        try draft.validate()
        if let reason = Self.lockReason(bound: draft.dictionary, current: DictionaryIdentity(reader: reader)) { throw CodingError.versionLocked(reason) }
        let extraction = draft.listing
        let indexedTerms = Dictionary(uniqueKeysWithValues: extraction.terms.map { ($0.id, $0) })
        for decision in draft.decisions {
            guard let term = indexedTerms[decision.termID] else { throw CodingError.invalidTerm }
            try Self.validateDecision(decision, term: term, reader: reader)
        }
        listing = extraction; self.reader = reader; dictionary = DictionaryIdentity(reader: reader)
        termsByID = Dictionary(uniqueKeysWithValues: extraction.terms.map { ($0.id, $0) })
        decisions = Dictionary(uniqueKeysWithValues: draft.decisions.map { ($0.termID, $0) })
    }
    /// Explicitly starts a new review from the draft's verbatim and selected provenance.
    /// No old decision or candidate is carried across dictionary identities.
    public static func restarting(draft: DraftPack, reader: Mdx2Reader) throws -> CodingSession {
        try draft.validate()
        return try CodingSession(listing: draft.listing, reader: reader)
    }
    static func lockReason(bound: DictionaryIdentity, current: DictionaryIdentity) -> CodingLockReason? {
        if bound.version != current.version { return .versionMismatch(expected: bound.version, actual: current.version) }
        if bound.sourceSignature != current.sourceSignature { return .signatureMismatch(expected: bound.sourceSignature, actual: current.sourceSignature) }
        return nil
    }
    public func updateActiveDictionary(_ reader: Mdx2Reader) { self.reader = reader; generation += 1 }
    public var status: CodingSessionStatus { Self.lockReason(bound: dictionary, current: DictionaryIdentity(reader: reader)).map(CodingSessionStatus.versionLocked) ?? .ready }
    private func requireCurrentDictionary() throws {
        if let reason = Self.lockReason(bound: dictionary, current: DictionaryIdentity(reader: reader)) { throw CodingError.versionLocked(reason) }
    }
    public func snapshot() -> CodingSnapshot {
        let items = listing.terms.map { CodingItem(term: $0, suggestion: suggestions[$0.id], decision: decisions[$0.id]!) }
        let summary = CodingSummary(totalTerms: items.count, occurrenceCount: listing.occurrenceCount,
            pending: items.filter { $0.decision.state == .pending }.count,
            accepted: items.filter { $0.decision.state == .accepted }.count,
            modified: items.filter { $0.decision.state == .modified }.count,
            rejected: items.filter { $0.decision.state == .rejected }.count,
            querySplit: items.filter { $0.decision.state == .querySplit }.count,
            eligibleExact: status == .ready ? items.filter { $0.decision.state == .pending && $0.suggestion?.hits.contains(where: \.isEligibleForExactBatchAccept) == true && $0.suggestion?.compoundAlert == nil }.count : 0,
            withWarnings: items.filter { $0.suggestion?.compoundAlert != nil || $0.suggestion?.hits.contains(where: { $0.clinicalWarning != nil }) == true }.count)
        return CodingSnapshot(sourceFilename: listing.sourceFilename, dictionary: dictionary, status: status,
                              columnOverrides: listing.columnOverrides, selectedMetaColumns: listing.selectedMetaColumns, items: items, summary: summary)
    }
    public func suggestBatch(chunkSize: Int = 20, candidateLimit: Int = 5,
                             progress: @escaping @Sendable (SuggestionProgress) -> Void = { _ in }) async throws {
        try requireCurrentDictionary(); try Task.checkCancellation()
        generation += 1; let taskGeneration = generation
        let engine = SearchEngine(reader: reader), size = min(max(1, chunkSize), 200), total = listing.terms.count
        progress(SuggestionProgress(completed: 0, total: total))
        for offset in stride(from: 0, to: total, by: size) {
            let chunk = Array(listing.terms[offset..<min(total, offset + size)])
            let task = Task.detached(priority: .userInitiated) {
                var results = [(String, SearchResponse)]()
                var options = SearchOptions(); options.levels = [.llt]; options.limit = min(max(1, candidateLimit), 50)
                for term in chunk { try Task.checkCancellation(); results.append((term.id, engine.search(term.rawTerm, options: options))) }
                return results
            }
            let results = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            try Task.checkCancellation(); try requireCurrentDictionary()
            guard taskGeneration == generation else { throw CodingError.superseded }
            for (id, response) in results { suggestions[id] = response }
            progress(SuggestionProgress(completed: min(total, offset + size), total: total))
        }
    }
    static func hasCompound(_ term: ListingTerm, reader: Mdx2Reader) -> Bool {
        let current = reader.table.ids("raw:" + term.rawTerm).compactMap { reader.term(at: Int($0)) }.contains { $0.level == .llt && $0.current }
        return !current && !ClinicalLinguistics.compoundSegments(term.rawTerm).isEmpty
    }
    static func validatedCodes(llt: UInt32?, pt: UInt32?, reader: Mdx2Reader) throws -> (MedDRATerm, MedDRATerm, PrimarySOC) {
        guard let code = llt, let term = reader.term(code: code, level: .llt), term.current else { throw CodingError.invalidDecision("所选代码不是当前有效 LLT，不能正式编码。") }
        guard let parent = reader.term(code: term.parentPT, level: .pt), pt == nil || pt == parent.code else { throw CodingError.invalidDecision("LLT 与提供的父级 PT 不一致。") }
        guard let soc = reader.primarySOC(for: term) else { throw CodingError.invalidDecision("所选术语缺少可核验的主 SOC。") }
        return (term, parent, soc)
    }
    static func validateDecision(_ decision: CodingDecision, term: ListingTerm, reader: Mdx2Reader) throws {
        guard decision.note.utf8.count <= 1_048_576 else { throw CodingError.invalidDecision("备注超过 1 MB") }
        if decision.state == .accepted || decision.state == .modified {
            let codes = try validatedCodes(llt: decision.lltCode, pt: decision.ptCode, reader: reader)
            guard decision.ptCode == codes.1.code, decision.primarySOCCode == codes.2.code else { throw CodingError.invalidDecision("草稿中的 PT 或主 SOC 与当前词典不一致。") }
            if hasCompound(term, reader: reader) {
                guard decision.state == .modified, !decision.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CodingError.invalidDecision("复合事件不能直接接受；请标记待质疑/拆分，或人工改码并填写依据。") }
            }
        } else if decision.lltCode != nil || decision.ptCode != nil || decision.primarySOCCode != nil { throw CodingError.invalidDecision("待审、拒绝或待质疑状态不能携带正式编码。") }
    }
    public func applyDecision(termID: String, input: DecisionInput) throws {
        try requireCurrentDictionary()
        guard let term = termsByID[termID] else { throw CodingError.invalidTerm }
        var llt: UInt32?, pt: UInt32?, soc: UInt32?
        if input.state == .accepted || input.state == .modified {
            let codes = try Self.validatedCodes(llt: input.lltCode, pt: input.ptCode, reader: reader)
            llt = codes.0.code; pt = codes.1.code; soc = codes.2.code
        } else if input.lltCode != nil || input.ptCode != nil { throw CodingError.invalidDecision("该状态不接受 LLT/PT 代码，请清除代码后再提交。") }
        let decision = CodingDecision(termID: termID, state: input.state, lltCode: llt, ptCode: pt, primarySOCCode: soc, note: input.note, updatedAt: Self.now())
        try Self.validateDecision(decision, term: term, reader: reader)
        decisions[termID] = decision
    }
    public func acceptExactMatches(termIDs: [String]? = nil) throws -> BatchAcceptanceResult {
        try requireCurrentDictionary(); try Task.checkCancellation()
        let ids = termIDs ?? listing.terms.map(\.id)
        guard Set(ids).count == ids.count, ids.allSatisfy({ termsByID[$0] != nil }) else { throw CodingError.invalidTerm }
        var skipped = [AcceptanceSkip](), accepted = [CodingDecision]()
        for id in ids {
            try Task.checkCancellation()
            let term = termsByID[id]!
            guard decisions[id]?.state == .pending else { skipped.append(AcceptanceSkip(termID: id, reasonZh: "已有审阅决定，未覆盖")); continue }
            guard let suggestion = suggestions[id] else { skipped.append(AcceptanceSkip(termID: id, reasonZh: "尚未生成建议")); continue }
            let exact = reader.table.ids("raw:" + term.rawTerm).compactMap { reader.term(at: Int($0)) }.filter { $0.level == .llt && $0.current }
            guard suggestion.compoundAlert == nil, !Self.hasCompound(term, reader: reader), exact.count == 1,
                  let hit = suggestion.hits.first(where: \.isEligibleForExactBatchAccept), hit.matchChannel == .c0,
                  hit.term.code == exact[0].code, hit.term.parentPT == exact[0].parentPT,
                  exact[0].zh.utf8.elementsEqual(term.rawTerm.utf8) || exact[0].en.utf8.elementsEqual(term.rawTerm.utf8) else {
                skipped.append(AcceptanceSkip(termID: id, reasonZh: "不满足原词字面、唯一当前 LLT、合法父 PT 和非复合四重条件")); continue
            }
            do {
                let codes = try Self.validatedCodes(llt: exact[0].code, pt: exact[0].parentPT, reader: reader)
                let decision = CodingDecision(termID: id, state: .accepted, lltCode: codes.0.code, ptCode: codes.1.code, primarySOCCode: codes.2.code, note: decisions[id]?.note ?? "", updatedAt: Self.now())
                try Self.validateDecision(decision, term: term, reader: reader); accepted.append(decision)
            } catch { skipped.append(AcceptanceSkip(termID: id, reasonZh: error.localizedDescription)) }
        }
        try requireCurrentDictionary()
        for decision in accepted { decisions[decision.termID] = decision }
        return BatchAcceptanceResult(acceptedCount: accepted.count, skipped: skipped)
    }
    public func encodeDraftPack() throws -> Data { try DraftPack.encodeDraftPack(snapshot: snapshot()) }
    public func exportCodedCSV() throws -> Data {
        try requireCurrentDictionary(); return try CSVExporter.coded(snapshot: snapshot(), reader: reader)
    }
    public func exportExceptionsCSV() throws -> Data {
        try requireCurrentDictionary()
        // Generate missing compound references without modifying review state.
        return try CSVExporter.exceptions(snapshot: snapshot(), reader: reader)
    }
}
