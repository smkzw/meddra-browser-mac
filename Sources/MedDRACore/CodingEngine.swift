import Foundation

/// Remove system annotations without collapsing spaces inside the reviewer's text.
public func substantiveRationale(from note: String) -> String {
    let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "｜|；;·:：-"))
    let text = note.replacingOccurrences(of: #"沿\s*用\s*上\s*轮\s*签\s*核"#, with: "", options: .regularExpression)
    let content = text.trimmingCharacters(in: text == note ? .whitespacesAndNewlines : separators)
    return content.rangeOfCharacter(from: .alphanumerics) == nil ? "" : content
}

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
        case .signatureMismatch: return "当前词典与导入时的词典不一致，请切回原词典或重新生成编码建议。"
        }
    }
}
public enum CodingSessionStatus: Equatable, Sendable { case ready, versionLocked(CodingLockReason) }
public enum CodingError: Error, LocalizedError, Equatable {
    case versionLocked(CodingLockReason), invalidTerm, invalidDecision(String), invalidDraft(String), superseded
    public var errorDescription: String? {
        switch self {
        case .versionLocked(let reason): return reason.messageZh
        case .invalidTerm: return "当前清单中找不到这条原话。"
        case .invalidDecision(let reason), .invalidDraft(let reason): return reason
        case .superseded: return "本次建议任务已被后续任务替代。"
        }
    }
}
public enum ReviewState: String, Codable, CaseIterable, Sendable {
    case pending, accepted, modified, rejected, querySplit
    public var labelZh: String {
        switch self { case .pending: return "需关注"; case .accepted: return "人工接受"; case .modified: return "人工改码"; case .rejected: return "已忽略"; case .querySplit: return "待质疑" }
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
    public internal(set) var baselineSourceName: String?
    public internal(set) var baselineDictionaryVersion: String?
    var automaticSource:String?
    public var inheritedFromBaseline: Bool { baselineSourceName != nil }
}
public struct CodingItem: Sendable {
    public let term: ListingTerm
    public let suggestion: SearchResponse?
    public let decision: CodingDecision
    public let diff: CodingDiff?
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
    public let diffSummary: CodingDiffSummary?
    var fingerprint: String?
    var overrides = [ScopedDecision]()
}
public struct SuggestionProgress: Sendable { public let completed: Int; public let total: Int }
public struct AcceptanceSkip: Sendable { public let termID: String; public let reasonZh: String }
public struct BatchAcceptanceResult: Sendable { public let acceptedCount: Int; public let skipped: [AcceptanceSkip] }

// Native window delegates must decide synchronously even before a UI refresh.
public final class UnsavedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var dirty = false
    public var value:Bool { lock.withLock { dirty } }
    func update(_ next:Bool) { lock.withLock { dirty = next } }
}
public actor CodingSession {
    public nonisolated let sessionID = UUID()
    public var revisionToken: CodingRevision {
        CodingRevision(sessionID:sessionID, dictionary:dictionary, revision:viewRevision)
    }
    public var canUndoRowOverride: Bool { !undoRows.isEmpty }
    private func check(_ token: CodingRevision) throws {
        try requireCurrentDictionary()
        try Task.checkCancellation()
        guard token == revisionToken else { throw CodingError.superseded }
    }
    public nonisolated let unsaved = UnsavedFlag()
    public private(set) var lastAIBatch:AIBatchResult?
    public nonisolated let dictionary: DictionaryIdentity
    private var listing: ListingExtraction
    private var fingerprint: String?
    private var savedRowCount: Int?
    private var overrides = [OccurrenceKey:ScopedDecision]()
    public nonisolated let batchID: UUID
    public private(set) var mode: WorkbenchMode
    private var submitted: [OccurrenceKey:AuditRow]
    public private(set) var groups: [ColumnReference:[Int]]
    private var unlinked = [ReviewRowID:AuditResolution]()
    private var queries = [OccurrenceKey:StudyQueryRecord]()
    public var queryLedger: [StudyQueryRecord] {
        syncQueries()
        return queries.values.sorted { ($0.sheetName,$0.originalRowNumber,$0.columnIndex) < ($1.sheetName,$1.originalRowNumber,$1.columnIndex) }
    }
    private struct PriorRows {
        var keys:Set<OccurrenceKey>
        var overrides:[OccurrenceKey:ScopedDecision]
        var unlinked:[ReviewRowID:AuditResolution]
    }
    private var undoRows = [PriorRows]()
    private var batchTask: Task<AIBatchResult,Error>?
    private let occurrenceTotal: Int
    private let reader: Mdx2Reader
    private var active: DictionaryIdentity?
    private var positions = [String:(Int,Int)](), rows = [String:CodingRowSummary]()
    private var counts = [CodingType:[CodingStatus:Int]]()
    private var projectKeys = Set<String>()
    private var savedMatches = [String:SavedDecision](), decisionConflicts = Set<String>()
    private var reviewHolds = [String:String]()
    private var aiResults = [String:AIRecommendation]()
    private var requests = [String:Task<AIRecommendation?,Error>]()
    private var requestIDs = [String:UUID]()
    private func cancelRequests() {
        batchTask?.cancel()
        requests.values.forEach { $0.cancel() }
        requests.removeAll()
        requestIDs.removeAll()
    }
    public private(set) var viewRevision:UInt64 = 0
    private var decisions: [String: CodingDecision]
    private var suggestions = [String: SearchResponse]()
    public private(set) var editRevision: UInt64 = 0
    public private(set) var savedRevision: UInt64 = 0
    private var stateCounts = [ReviewState:Int]()
    private var warningCount = 0, exactCount = 0
    private var pageCache = [CodingPageKey:[Int]]()
    private var generation = 0
    private var diffs = [String:CodingDiff]()
    private var baselineName: String?
    private var baselineVersion: String?
    private let termsByID: [String: ListingTerm]
    static func now() -> Date { Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970 * 1000) / 1000) }
    public init(listing: ListingExtraction, reader: Mdx2Reader, batchID:UUID = UUID(),
                reviewRows:[AuditRow]? = nil, reviewBindings:[ColumnReference:[Int]] = [:]) throws {
        self.batchID = batchID
        try DraftPack.validateListing(listing)
        let inspection = try AuditCheck.inspect(listing,reader:reader,batch:batchID,bindings:reviewBindings,checkRows:reviewRows == nil)
        groups = inspection.1
        let review = reviewRows ?? inspection.0
        submitted = Dictionary(review.map { ($0.id.key,$0) }, uniquingKeysWith: { first,_ in first })
        mode = review.isEmpty ? .coding : .review
        fingerprint = listing.source?.fingerprint; self.listing = listing; self.occurrenceTotal = listing.occurrenceCount; self.reader = reader; dictionary = DictionaryIdentity(reader: reader)
        termsByID = Dictionary(uniqueKeysWithValues: listing.terms.map { ($0.id, $0) })
        stateCounts = [.pending:listing.terms.count]
        let now = Self.now()
        decisions = Dictionary(uniqueKeysWithValues: listing.terms.map {
            ($0.id, CodingDecision(termID: $0.id, state: .pending, lltCode: nil, ptCode: nil, primarySOCCode: nil, note: "", updatedAt: now))
        })
    }
    public init(draft: DraftPack, reader: Mdx2Reader, batch:StudyBatchRecord? = nil,
                supplement:ReviewSupplement? = nil) throws {
        batchID = batch?.id ?? UUID()
        mode = batch?.mode ?? .coding
        groups = batch?.groups ?? [:]
        savedRowCount = batch?.stats.rows
        submitted = Dictionary((supplement?.submitted ?? []).map { ($0.id.key,$0) },uniquingKeysWith:{ first,_ in first })
        unlinked = supplement?.unlinked ?? [:]
        queries = Dictionary((supplement?.queries ?? []).map { ($0.key,$0) },uniquingKeysWith:{ first,_ in first })
        try draft.validate()
        if let reason = Self.lockReason(bound: draft.dictionary, current: DictionaryIdentity(reader: reader)) { throw CodingError.versionLocked(reason) }
        let extraction = draft.listing
        let indexedTerms = Dictionary(uniqueKeysWithValues: extraction.terms.map { ($0.id, $0) })
        for decision in draft.decisions {
            guard let term = indexedTerms[decision.termID] else { throw CodingError.invalidTerm }
            try Self.validateDecision(decision, term: term, reader: reader)
        }
        fingerprint = draft.fingerprint
        for entry in draft.overrides ?? [] {
            guard let term = indexedTerms[entry.decision.termID] else { throw CodingError.invalidTerm }
            try Self.validateDecision(entry.decision,term:term,reader:reader)
            if let inherited = entry.inherited { try Self.validateDecision(inherited,term:term,reader:reader) }
            if entry.decision.state != .pending { overrides[entry.key] = entry }
        }
        listing = extraction; self.occurrenceTotal = extraction.occurrenceCount; self.reader = reader; dictionary = DictionaryIdentity(reader: reader)
        termsByID = Dictionary(uniqueKeysWithValues: extraction.terms.map { ($0.id, $0) })
        decisions = Dictionary(uniqueKeysWithValues: draft.decisions.map { ($0.termID, $0) })
        for decision in draft.decisions { stateCounts[decision.state,default:0] += 1 }
    }
    /// Marks only the captured revision saved; later edits remain dirty.
    public func markSaved(revision:UInt64) { if revision <= editRevision { savedRevision = max(savedRevision,revision); unsaved.update(isDirty) } }
    public var isDirty:Bool { editRevision != savedRevision }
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
    public func updateActiveDictionary(_ reader: Mdx2Reader) { cancelRequests(); active = DictionaryIdentity(reader:reader); generation += 1 }
    public var status: CodingSessionStatus { Self.lockReason(bound: dictionary, current: active ?? dictionary).map(CodingSessionStatus.versionLocked) ?? .ready }
    private func requireCurrentDictionary() throws {
        if let reason = Self.lockReason(bound: dictionary, current: active ?? dictionary) { throw CodingError.versionLocked(reason) }
    }
    public var summary: CodingSummary {
        CodingSummary(totalTerms:listing.terms.count,occurrenceCount:occurrenceTotal,
            pending:stateCounts[.pending,default:0],accepted:stateCounts[.accepted,default:0],modified:stateCounts[.modified,default:0],rejected:stateCounts[.rejected,default:0],querySplit:stateCounts[.querySplit,default:0],eligibleExact:status == .ready ? exactCount:0,withWarnings:warningCount)
    }
    private func eligible(_ id:String) -> Bool { decisions[id]?.state == .pending && suggestions[id]?.compoundAlert == nil && suggestions[id]?.hits.contains(where: \.isEligibleForExactBatchAccept) == true }
    private func warned(_ id:String) -> Bool { suggestions[id]?.compoundAlert != nil || suggestions[id]?.hits.contains(where:{$0.clinicalWarning != nil}) == true }
    @discardableResult
    private func setDecision(_ decision:CodingDecision) -> CodingRowDelta {
        prepareRows()
        let id = decision.termID, oldEligible = eligible(id)
        stateCounts[decisions[id]!.state,default:0] -= 1
        decisions[id] = decision; stateCounts[decision.state,default:0] += 1
        exactCount += (eligible(id) ? 1:0) - (oldEligible ? 1:0)
        editRevision += 1; unsaved.update(true); pageCache.removeAll()
        return updateRow(id)
    }
    public func snapshot() -> CodingSnapshot {
        let items = listing.terms.map { CodingItem(term: $0, suggestion: suggestions[$0.id], decision: decisions[$0.id]!, diff: diffs[$0.id]) }
        return CodingSnapshot(sourceFilename: listing.sourceFilename, dictionary: dictionary, status: status,
                              columnOverrides: listing.columnOverrides, selectedMetaColumns: listing.selectedMetaColumns, items: items, summary: summary, diffSummary: diffSummary, fingerprint:fingerprint, overrides:Array(overrides.values))
    }
    public func suggestBatch(chunkSize: Int = 20, candidateLimit: Int = 12, store:DecisionStore? = nil, client:LLMClient? = nil,
                             pipeline:CodingPipeline? = nil,
                             progress: @escaping @Sendable (SuggestionProgress) -> Void = { _ in }) async throws {
        try requireCurrentDictionary(); try Task.checkCancellation()
        cancelRequests()
        generation += 1; let taskGeneration = generation
        prepareRows()
        let lookup = try await store?.lookup(for:dictionary) ?? DecisionLookup()
        let index = lookup.matches, incompatible = lookup.incompatible
        projectKeys = lookup.projectKeys
        let engine = SearchEngine(reader: reader), size = min(max(1, chunkSize), 200), total = listing.terms.count
        progress(SuggestionProgress(completed: 0, total: total))
        for offset in stride(from: 0, to: total, by: size) {
            let chunk = Array(listing.terms[offset..<min(total, offset + size)])
            let task = Task.detached(priority: .userInitiated) {
                var results = [(String, SearchResponse)]()
                var options = SearchOptions(); options.levels = [.llt]; options.includeSMQ = false; options.limit = min(max(12, candidateLimit), 50)
                for term in chunk {
                    try Task.checkCancellation()
                    let query = term.rawTerm
                    var response = engine.search(query, options: options)
                    if let old = Self.nonCurrentSource(query,reader:engine.reader) {
                        let warning = ClinicalWarning(type:.nonCurrentLLT,messageZh:"原词对应非现行 LLT")
                        let hit = SearchHit(reasonKind:.nonCurrent,literalSelection:nil,term:old,score:99,matchChannel:.c0,matchLabelZh:"非现行 LLT",
                            explanationZh:warning.messageZh,primarySOC:engine.reader.primarySOC(for:old),
                            clinicalWarning:warning,isEligibleForExactBatchAccept:false)
                        response = SearchResponse(rawQuery:query,plan:response.plan,
                            hits:[hit] + response.hits.prefix(options.limit-1),compoundAlert:response.compoundAlert,smqs:response.smqs)
                    }
                    results.append((term.id,response))
                }
                return results
            }
            let results = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            try Task.checkCancellation(); try requireCurrentDictionary()
            guard taskGeneration == generation else { throw CodingError.superseded }
            for (id, response) in results {
                let oldExact = eligible(id), oldWarning = warned(id)
                aiResults[id] = nil
                suggestions[id] = response
                savedMatches[id] = nil; decisionConflicts.remove(id)
                if let term = termsByID[id], let saved = index[ListingTerm.key(response.plan.normalized,term.codingType)] {
                    if let (_,_,soc) = try? Self.validatedCodes(llt:saved.lltCode,pt:saved.ptCode,reader:reader), soc.code == saved.socCode {
                        savedMatches[id] = saved
                    } else { decisionConflicts.insert(id) }
                } else if let term = termsByID[id], incompatible.contains(ListingTerm.key(response.plan.normalized,term.codingType)) {
                    decisionConflicts.insert(id)
                }
                updateRow(id)
                exactCount += (eligible(id) ? 1:0) - (oldExact ? 1:0)
                warningCount += (warned(id) ? 1:0) - (oldWarning ? 1:0)
            }
            pageCache.removeAll()
            progress(SuggestionProgress(completed: min(total, offset + size), total: total))
        }
        if let client, client.enabled { try await supplementAI(client, pipeline:pipeline) }
    }
    static func nonCurrentSource(_ query:String, reader:Mdx2Reader) -> MedDRATerm? {
        if query.count == 8, let code = UInt32(query), let term = reader.term(code:code,level:.llt) {
            return term.current ? nil : term
        }
        let n = ClinicalLinguistics.normalize(query)
        let matches = ([n] + ClinicalLinguistics.officialVariants(n)).flatMap { reader.table.ids("n:"+$0) }
            .compactMap { reader.term(at:Int($0)) }.filter { $0.level == .llt }
        return matches.contains(where: \.current) ? nil : matches.first
    }
    static func hasCompound(_ term: ListingTerm, reader: Mdx2Reader) -> Bool {
        !ClinicalLinguistics.compoundSegments(term.rawTerm, reader:reader).isEmpty
    }
    static func validatedCodes(llt: UInt32?, pt: UInt32?, reader: Mdx2Reader) throws -> (MedDRATerm, MedDRATerm, PrimarySOC) {
        guard let code = llt, let term = reader.term(code: code, level: .llt), term.current else { throw CodingError.invalidDecision("请选择现行 LLT 后再确认编码。") }
        guard let parent = reader.term(code: term.parentPT, level: .pt), pt == nil || pt == parent.code else { throw CodingError.invalidDecision("该 LLT 对应的 PT 与所选 PT 不同。") }
        guard let soc = reader.primarySOC(for: term), parent.primarySOC == soc.code else { throw CodingError.invalidDecision("无法确认主 SOC，请检查词典。") }
        return (term, parent, soc)
    }
    static func validateDecision(_ decision: CodingDecision, term: ListingTerm, reader: Mdx2Reader) throws {
        guard decision.note.utf8.count <= 1_048_576 else { throw CodingError.invalidDecision("备注超过 1 MB") }
        if decision.state == .accepted || decision.state == .modified {
            let codes = try validatedCodes(llt: decision.lltCode, pt: decision.ptCode, reader: reader)
            guard decision.ptCode == codes.1.code, decision.primarySOCCode == codes.2.code else { throw CodingError.invalidDecision("草稿中的 PT 或主 SOC 与当前词典不一致。") }
            if decision.state == .accepted && nonCurrentSource(term.rawTerm,reader:reader) != nil {
                throw CodingError.invalidDecision("原词为非现行 LLT")
            }
            if hasCompound(term, reader: reader) {
                guard decision.state == .modified, !substantiveRationale(from: decision.note).isEmpty else { throw CodingError.invalidDecision("复合事件改码需填写依据。") }
            }
        } else if decision.lltCode != nil || decision.ptCode != nil || decision.primarySOCCode != nil { throw CodingError.invalidDecision("需关注、已忽略或待质疑状态不能携带正式编码。") }
    }
    @discardableResult
    public func applyDecision(termID: String, input: DecisionInput) throws -> CodingRowDelta {
        try requireCurrentDictionary()
        for o in termsByID[termID]?.occurrences ?? [] { try checkReview(OccurrenceKey(o),input) }
        let decision = try makeDecision(termID:termID,input:input)
        guard !overrides.values.contains(where: { $0.decision.termID == termID }) else {
            throw CodingError.invalidDecision("该原话已有分表或逐行决定，请指定工作表和特例范围。")
        }
        return setDecision(decision)
    }
    private func makeDecision(termID:String,input:DecisionInput) throws -> CodingDecision {
        guard let term = termsByID[termID] else { throw CodingError.invalidTerm }
        var llt: UInt32?, pt: UInt32?, soc: UInt32?
        if input.state == .accepted || input.state == .modified {
            let codes = try Self.validatedCodes(llt: input.lltCode, pt: input.ptCode, reader: reader)
            llt = codes.0.code; pt = codes.1.code; soc = codes.2.code
        } else if input.lltCode != nil || input.ptCode != nil { throw CodingError.invalidDecision("该状态不接受 LLT/PT 代码，请清除代码后再提交。") }
        let decision = CodingDecision(termID: termID, state: input.state, lltCode: llt, ptCode: pt, primarySOCCode: soc, note: input.note, updatedAt: Self.now())
        try Self.validateDecision(decision, term: term, reader: reader)
        try Task.checkCancellation()
        return decision
    }
    private func checkedScope(_ scope:CodingScope?) throws -> CodingScope {
        if let scope {
            if case .positions(_, let token?) = scope { try check(token) }
            if case .ids(let ids) = scope, !ids.allSatisfy({ termsByID[$0] != nil }) { throw CodingError.invalidTerm }
            return scope
        }
        guard Set(listing.terms.map(\.codingType)).count <= 1 else { throw CodingError.invalidDecision("请选择要处理的编码类型，或选择全部类型") }
        return .all
    }
    public func acceptExactMatches(termIDs: [String]? = nil, scope:CodingScope? = nil) throws -> BatchAcceptanceResult {
        try requireCurrentDictionary(); try Task.checkCancellation()
        if case .positions = scope { throw CodingError.invalidTerm }
        let range = try checkedScope(scope ?? termIDs.map { .ids(Set($0)) })
        let ids = termIDs ?? listing.terms.filter(range.contains).map(\.id)
        guard ids.allSatisfy({ termsByID[$0].map(range.contains) == true }) else { throw CodingError.invalidTerm }
        guard Set(ids).count == ids.count, ids.allSatisfy({ termsByID[$0] != nil }) else { throw CodingError.invalidTerm }
        var skipped = [AcceptanceSkip](), accepted = [CodingDecision]()
        for id in ids {
            try Task.checkCancellation()
            let term = termsByID[id]!
            guard decisions[id]?.state == .pending, diffs[id]?.category != .dictionaryConflict, !decisionConflicts.contains(id), decisions[id]?.note.hasPrefix("旧档混域｜") != true else { skipped.append(AcceptanceSkip(termID: id, reasonZh: "已有审阅决定，未覆盖")); continue }
            guard let suggestion = suggestions[id] else { skipped.append(AcceptanceSkip(termID: id, reasonZh: "尚未生成建议")); continue }
            let exact = reader.table.ids("raw:" + term.rawTerm).compactMap { reader.term(at: Int($0)) }.filter { $0.level == .llt && $0.current }
            guard suggestion.compoundAlert == nil, !Self.hasCompound(term, reader: reader),
                  let preferred = SearchEngine.preferredLiteral(exact, query: term.rawTerm, reader: reader)?.term,
                  let hit = suggestion.hits.first(where: \.isEligibleForExactBatchAccept), hit.matchChannel == .c0,
                  hit.term.code == preferred.code, hit.term.parentPT == preferred.parentPT,
                  preferred.zh.utf8.elementsEqual(term.rawTerm.utf8) || preferred.en.utf8.elementsEqual(term.rawTerm.utf8) else {
                skipped.append(AcceptanceSkip(termID: id, reasonZh: "未能从非可能有多项事件中精确确定现行 LLT、父 PT 和主 SOC")); continue
            }
            do {
                let codes = try Self.validatedCodes(llt: preferred.code, pt: preferred.parentPT, reader: reader)
                for o in term.occurrences { try checkReview(OccurrenceKey(o),.init(state:.accepted,lltCode:codes.0.code)) }
                let decision = CodingDecision(termID: id, state: .accepted, lltCode: codes.0.code, ptCode: codes.1.code, primarySOCCode: codes.2.code, note: decisions[id]?.note ?? "", updatedAt: Self.now())
                try Self.validateDecision(decision, term: term, reader: reader); accepted.append(decision)
            } catch { skipped.append(AcceptanceSkip(termID: id, reasonZh: error.localizedDescription)) }
        }
        try requireCurrentDictionary()
        try Task.checkCancellation()
        for decision in accepted { setDecision(decision) }
        return BatchAcceptanceResult(acceptedCount: accepted.count, skipped: skipped)
    }
    public func saveDraftPack(to url:URL) async throws -> UInt64 {
        let frozen=snapshot(),revision=editRevision
        let task=Task.detached(priority:.userInitiated) { try DraftPack.write(snapshot:frozen,to:url) }
        try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
        markSaved(revision:revision)
        return revision
    }
    public func encodeDraftPack() throws -> Data { try DraftPack.encodeDraftPack(snapshot: snapshot()) }
    public func exportCodedCSV(scope:CodingScope? = nil) throws -> Data {
        try requireCurrentDictionary(); return try CSVExporter.coded(snapshot: exportSnapshot(checkedScope(scope)), reader: reader)
    }
    public func exportExceptionsCSV(scope:CodingScope? = nil) throws -> Data {
        try requireCurrentDictionary()
        // Generate missing compound references without modifying review state.
        return try CSVExporter.exceptions(snapshot: exportSnapshot(checkedScope(scope)), reader: reader)
    }
}

public struct CodingFilter: Hashable, Sendable {
    public var state: ReviewState?
    public var text: String
    public var diff: DiffFilter
    public init(state:ReviewState? = nil,text:String = "",diff:DiffFilter = .all) { self.state=state;self.text=text;self.diff=diff }
}
public enum CodingSort: Hashable, Sendable { case source, rawTerm }
private struct CodingPageKey:Hashable { let filter:CodingFilter; let sort:CodingSort }
public struct CodingItemRow: Sendable {
    public let id:String, rawTerm:String
    public let codingType:CodingType
    public let occurrenceCount:Int
    public let decision:CodingDecision
    public let diff: CodingDiff?
    public let llt:MedDRATerm?, pt:MedDRATerm?, primarySOC:PrimarySOC?
}
public struct CodingItemsPage: Sendable { public let items:[CodingItemRow]; public let total:Int; public let revision:UInt64 }
public struct OccurrencePage: Sendable { public let items:[ListingOccurrence]; public let total:Int }
public struct CodingExportBundle: Sendable {
    public let formalCount:Int, exceptionCount:Int, queryCount:Int, ignoredCount:Int
    public let directory:URL
    public let revision:UInt64
    public var codedCSV:URL { directory.appendingPathComponent("coded.csv") }
    public var ignoredCSV:URL { directory.appendingPathComponent("ignored.csv") }
    public var exceptionsCSV:URL { directory.appendingPathComponent("exceptions.csv") }
    public var manifest:URL { directory.appendingPathComponent("manifest.json") }
}
extension CodingSession {
    private func visibleSuggestion(for decision: CodingDecision) -> MedDRATerm? {
        guard let suggestion = suggestions[decision.termID],
              suggestion.compoundAlert == nil || decision.state == .modified else { return nil }
        return suggestion.hits.first?.term
    }

    public func itemsPage(filter:CodingFilter = CodingFilter(),sort:CodingSort = .source,offset:Int=0,limit:Int=50) -> CodingItemsPage {
        let key=CodingPageKey(filter:filter,sort:sort)
        let cached=pageCache[key]
        var indices = cached ?? listing.terms.indices.filter { index in
            let term=listing.terms[index]
            guard let decision=decisions[term.id], filter.diff.matches(diffs[term.id], decision: decision), filter.state == nil || decision.state == filter.state else { return false }
            if filter.text.isEmpty || term.rawTerm.localizedCaseInsensitiveContains(filter.text)
                || term.codingType.rawValue.localizedCaseInsensitiveContains(filter.text) { return true }
            let suggested=visibleSuggestion(for:decision)
            if [decision.lltCode,decision.ptCode,suggested?.code].compactMap({ $0 }).contains(where:{ String($0).contains(filter.text) }) { return true }
            let selected=decision.lltCode.flatMap { reader.term(code:$0,level:.llt) }
            let parent=decision.ptCode.flatMap { reader.term(code:$0,level:.pt) }
            return [selected,parent,suggested].compactMap { $0 }.contains {
                $0.zh.localizedCaseInsensitiveContains(filter.text) || $0.en.localizedCaseInsensitiveContains(filter.text)
            }
        }
        if cached == nil && sort == .rawTerm { indices.sort { (listing.terms[$0].rawTerm,$0) < (listing.terms[$1].rawTerm,$1) } }
        if pageCache.count > 8 { pageCache.removeAll() };pageCache[key] = indices
        let rows = indices.dropFirst(max(0,offset)).prefix(max(0,min(limit,200))).map { index in
            let t=listing.terms[index],d=decisions[t.id]!
            let llt=d.lltCode.flatMap { reader.term(code:$0,level:.llt) } ?? visibleSuggestion(for:d)
            let pt=llt.flatMap { reader.term(code:$0.parentPT,level:.pt) }
            return CodingItemRow(id:t.id,rawTerm:t.rawTerm,codingType:t.codingType,occurrenceCount:t.occurrences.count,decision:d,diff:diffs[t.id],llt:llt,pt:pt,primarySOC:llt.flatMap { reader.primarySOC(for:$0) })
        }
        return CodingItemsPage(items:rows,total:indices.count,revision:editRevision)
    }
    public func occurrencesPage(termID:String,offset:Int=0,limit:Int=100) -> OccurrencePage {
        let values=termsByID[termID]?.occurrences ?? []
        return OccurrencePage(items:Array(values.dropFirst(max(0,offset)).prefix(max(0,min(limit,500)))),total:values.count)
    }
    public func applyBatchDecision(termIDs:[String],input:DecisionInput) throws {
        try requireCurrentDictionary()
        guard input.state != .accepted else { throw CodingError.invalidDecision("批量接受仅限通过精确匹配核验的术语，请使用批量精确接受。") }
        guard Set(termIDs).count == termIDs.count else { throw CodingError.invalidTerm }
        let requested = Set(termIDs)
        guard !overrides.values.contains(where: { requested.contains($0.decision.termID) }) else {
            throw CodingError.invalidDecision("存在分表或逐行决定，请指定工作表和特例范围。")
        }
        var staged=[CodingDecision]()
        for id in termIDs {
            guard let term=termsByID[id] else { throw CodingError.invalidTerm }
            for o in term.occurrences { try checkReview(OccurrenceKey(o),input) }
            var llt:UInt32?,pt:UInt32?,soc:UInt32?
            if input.state == .modified {
                let codes=try Self.validatedCodes(llt:input.lltCode,pt:input.ptCode,reader:reader)
                llt=codes.0.code;pt=codes.1.code;soc=codes.2.code
            } else if input.lltCode != nil || input.ptCode != nil { throw CodingError.invalidDecision("该状态不能携带编码") }
            let d=CodingDecision(termID:id,state:input.state,lltCode:llt,ptCode:pt,primarySOCCode:soc,note:input.note,updatedAt:Self.now())
            try Self.validateDecision(d,term:term,reader:reader);staged.append(d)
        }
        try Task.checkCancellation()
        for decision in staged { setDecision(decision) }
    }
    /// Creates a new bundle directory atomically; an existing destination is never overwritten.
    public func exportBundle(to destination:URL,scope:CodingScope? = nil,expected:CodingRevision? = nil) async throws -> CodingExportBundle {
        try requireCurrentDictionary()
        if let expected { try check(expected) }
        let frozen=try exportSnapshot(checkedScope(scope)), revision=editRevision, reader=self.reader
        let task=Task.detached(priority:.userInitiated) {
            let fm=FileManager.default, temp=destination.deletingLastPathComponent().appendingPathComponent(".export-"+UUID().uuidString)
            try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer { try? fm.removeItem(at:temp) }
            let coded = try CSVExporter.write(snapshot:frozen,reader:reader,url:temp.appendingPathComponent("coded.csv"),exceptions:false)
            let exceptions = try CSVExporter.write(snapshot:frozen,reader:reader,url:temp.appendingPathComponent("exceptions.csv"),exceptions:true)
            let ignored = frozen.items.filter { $0.decision.state == .rejected }
            let ignoredRows = ignored.flatMap { item in item.term.occurrences.map { [$0.sheet,String($0.row),String($0.column+1),item.term.codingType.rawValue,item.term.rawTerm,item.decision.note] } }
            try CSVExporter.encode(rows:[["来源Sheet","原始行号","来源列","编码类型","原词","备注"]] + ignoredRows).write(to:temp.appendingPathComponent("ignored.csv"))
            let manifest:[String:Any] = ["ignoredRowCount":ignoredRows.count,"revision":revision,"terms":frozen.summary.totalTerms,"occurrences":frozen.summary.occurrenceCount,"dictionaryVersion":frozen.dictionary.version,
                "sourceSignature":frozen.dictionary.sourceSignature,"codedRowCount":coded.rows,"exceptionRowCount":exceptions.rows,
                "codedCSVSHA256":coded.sha256,"exceptionsCSVSHA256":exceptions.sha256]
            try JSONSerialization.data(withJSONObject:manifest,options:.sortedKeys).write(to:temp.appendingPathComponent("manifest.json"))
            try Task.checkCancellation();try fm.moveItem(at:temp,to:destination)
            return CodingExportBundle(formalCount:coded.rows,exceptionCount:exceptions.rows,
                queryCount:frozen.items.filter { $0.decision.state == .querySplit }.reduce(0){ $0+$1.term.occurrences.count },
                ignoredCount:ignoredRows.count,directory:destination,revision:revision)
        }
        return try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
    }
}

extension CodingSession {
    public var diffSummary: CodingDiffSummary? {
        guard let name = baselineName else { return nil }
        var counts = [CodingDiffCategory:Int](), eligible = 0, inherited = 0
        for (id, diff) in diffs {
            counts[diff.category, default: 0] += 1
            guard diff.category == .unchangedInherited, let d = decisions[id] else { continue }
            if d.state == .pending && status == .ready { eligible += 1 }
            if !DiffFilter.changesOnly.matches(diff, decision: d) { inherited += 1 }
        }
        return CodingDiffSummary(baselineSourceName: name, baselineDictionaryVersion: baselineVersion,
            total: diffs.count, unchangedInherited: counts[.unchangedInherited, default: 0], eligible: eligible,
            inherited: inherited, added: counts[.added, default: 0], modifiedVerbatim: counts[.modifiedVerbatim, default: 0],
            dictionaryConflict: counts[.dictionaryConflict, default: 0])
    }

    @discardableResult
    public func compareBaseline(_ baseline: CodingBaseline) throws -> CodingDiffSummary {
        try requireCurrentDictionary()
        let result = try baseline.compare(listing, reader: reader)
        try Task.checkCancellation()
        diffs = result
        for id in positions.keys { updateRow(id) }
        baselineName = baseline.sourceName
        baselineVersion = baseline.dictionaryVersion
        pageCache.removeAll()
        return diffSummary!
    }

    public func clearBaselineComparison() {
        baselineName = nil
        baselineVersion = nil
        diffs.removeAll()
        for id in positions.keys { updateRow(id) }
        pageCache.removeAll()
    }

    /// An explicit selection is atomic:
    /// even one ineligible ID invalidates the entire operation.
    @discardableResult
    public func applyInheritedDecisions(termIDs: [String]? = nil, scope:CodingScope? = nil) throws -> Int {
        try requireCurrentDictionary()
        guard let name = baselineName else { throw CodingError.invalidDecision("请先比对上轮已确认清单。") }
        if case .positions = scope { throw CodingError.invalidTerm }
        let range = try checkedScope(scope ?? termIDs.map { .ids(Set($0)) })
        let ids = termIDs ?? listing.terms.filter(range.contains).compactMap {
            diffs[$0.id]?.category == .unchangedInherited && decisions[$0.id]?.state == .pending ? $0.id : nil
        }
        guard Set(ids).count == ids.count else { throw CodingError.invalidTerm }
        var staged = [CodingDecision]()
        for id in ids {
            try Task.checkCancellation()
            guard let diff = diffs[id], let term = termsByID[id], range.contains(term), diff.category == .unchangedInherited,
                  decisions[id]?.state == .pending, let state = diff.previousState, state == .accepted || state == .modified,
                  diff.inheritedOccurrenceCount == term.occurrences.count else {
                throw CodingError.invalidDecision("只能沿用未变更且未调整的上轮签核记录。")
            }
            let (llt, pt, soc) = try Self.validatedCodes(llt: diff.previousLLTCode, pt: diff.previousPTCode, reader: reader)
            guard !term.occurrences.contains(where:{ overrides[OccurrenceKey($0)] != nil }) else {
                throw CodingError.invalidDecision("已有逐行处置，不能覆盖本批决定。")
            }
            for o in term.occurrences { try checkReview(OccurrenceKey(o),.init(state:state,lltCode:llt.code)) }
            let original = substantiveRationale(from: diff.previousNote ?? "")
            let note = "沿用上轮签核" + (original.isEmpty ? "" : "｜" + original)
            let d = CodingDecision(termID: id, state: state, lltCode: llt.code, ptCode: pt.code, primarySOCCode: soc.code,
                                   note: note, updatedAt: Self.now(), baselineSourceName: name, baselineDictionaryVersion: baselineVersion)
            try Self.validateDecision(d, term: term, reader: reader)
            staged.append(d)
        }
        try Task.checkCancellation()
        for decision in staged { setDecision(decision) }
        return staged.count
    }
}

// Automatic results stay separate from the v1 draft's human decisions.
extension CodingSession {
    public func saveDecision(id:String, to store:DecisionStore, expected: CodingRevision? = nil,
                             displayedLLT: UInt32? = nil) throws {
        try requireCurrentDictionary()
        prepareRows()
        if let expected { try check(expected) }
        let items = effectiveOccurrenceSnapshot(scope:.ids([id]))
        guard let term = termsByID[id], let first = items.first, let code = first.row.llt?.code,
              displayedLLT == nil || displayedLLT == code,
              items.allSatisfy({ !$0.isException && $0.row.status.exportable &&
                  $0.row.status == first.row.status && $0.row.sourceKind == first.row.sourceKind &&
                  $0.row.llt?.code == code && $0.row.risk != .p0 && $0.row.risk != .p1 &&
                  $0.decision.state == first.decision.state && $0.decision.note == first.decision.note })
        else { throw CodingError.invalidDecision("存在特例、不同决定或未确认编码，请先逐行核对。") }
        try Self.validateDecision(first.decision,term:term,reader:reader)
        try store.saveValidated(domain:term.codingType,rawTerm:term.rawTerm,lltCode:code,
                                rationale:first.decision.note,reader:reader)
    }

    private func prepareRows() {
        guard positions.isEmpty else { return }
        var sizes = [CodingType:Int]()
        for (i,term) in listing.terms.enumerated() {
            positions[term.id] = (i,sizes[term.codingType,default:0])
            sizes[term.codingType,default:0] += 1
            updateRow(term.id)
        }
    }

    @discardableResult
    private func updateRow(_ id:String) -> CodingRowDelta {
        let term = termsByID[id]!, decision = decisions[id]!, response = suggestions[id]
        let top = response?.hits.first, diff = diffs[id], saved = savedMatches[id]
        let compound = response?.compoundAlert != nil, old = top?.term.current == false
        let manual = decision.state != .pending
        let ai = aiResults[id]
        var code = decision.lltCode, source = decision.state.labelZh
        var kind:SourceKind = .manual
        var state:CodingStatus = .attention, risk:CodingRisk = .p2
        switch decision.state {
        case .modified,.accepted:
            state = decision.inheritedFromBaseline ? .matched : .adjusted
            kind = decision.inheritedFromBaseline ? .inherited : .manual
            source = decision.inheritedFromBaseline ? "沿用" : decision.state.labelZh
        case .querySplit: state = .query
        case .rejected: state = .ignored
        case .pending:
            code = compound ? nil : top?.term.code
            kind = top == nil ? .unmatched : .local
            source = top?.explanationZh ?? "未找到合适术语"
            if old || decision.note.hasPrefix("旧档混域｜") || diff?.category == .dictionaryConflict || decisionConflicts.contains(id) {
                kind = old ? .nonCurrent : .conflict
                source = old ? "非现行 LLT" : "词典冲突"; risk = .p0
            } else if compound {
                kind = .compound; risk = .p1; source = "可能有多项事件"
            } else if top?.matchChannel == .c0, top?.clinicalWarning?.type == .ambiguous {
                kind = .ambiguous; source = "同名术语归属不同"
            } else if let hold = reviewHolds[id] {
                code = nil; kind = .ambiguous; risk = .p1; source = hold
            } else if let saved {
                kind = .saved; code = saved.lltCode; state = .matched; source = projectKeys.contains(ListingTerm.key(saved.normalizedRawTerm,saved.domain)) ? "项目决策库" : "决策库"
            } else if let ai {
                code = ai.llt.code; kind = .aiSuggestion; source = "AI 建议"
                #if INTERNAL_DGX
                let confident = ai.fastPass || ai.confidence >= 0.90
                let matchLabel = ai.fastPass ? "快速匹配" : "AI 匹配"
                #else
                let confident = ai.confidence >= 0.90
                let matchLabel = "AI 匹配"
                #endif
                if mode == .coding && confident && Self.safeAI(ai,raw:term.rawTerm,domain:term.codingType,hits:response?.hits ?? [],reader:reader) {
                    state = .matched; kind = .aiMatch; source = matchLabel
                }
            } else if let top, top.clinicalWarning == nil, top.score >= 91, top.matchChannel.rawValue <= 2,
                      !SearchEngine.negated(term.rawTerm),
                      top.literalSelection != nil || response?.hits.dropFirst().first?.score != top.score {
                state = .matched
            }
        }
        let llt = code.flatMap { reader.term(code:$0,level:.llt) }
        let pt = llt.flatMap { reader.term(code:$0.parentPT,level:.pt) }
        let soc = llt.flatMap { reader.term(code:$0.primarySOC,level:.soc) }
        var namesakes = [MedDRATerm]()
        if let llt {
            let name = llt.zh.isEmpty ? llt.en : llt.zh
            namesakes = reader.table.ids("raw:"+name).compactMap { reader.term(at:Int($0)) }
                .filter { $0.level == .llt && $0.current }.sorted { $0.code < $1.code }
        }
        if !manual && saved == nil && ai == nil && namesakes.count > 1 && top?.literalSelection == nil { state = .attention }
        if !manual, term.occurrences.contains(where: {
            guard let risk = submitted[OccurrenceKey($0)]?.risk else { return false }
            return risk == .p0 || risk == .p1
        }) {
            state = .attention
            risk = term.occurrences.contains(where:{ submitted[OccurrenceKey($0)]?.risk == .p0 }) ? .p0 : .p1
        }
        if state.exportable && (llt?.current != true || pt == nil || soc == nil) { state = .attention; risk = .p0 }
        if state.exportable || state == .ignored { risk = .ok }
        let row = CodingRowSummary(id:id,domain:term.codingType,rawTerm:term.rawTerm,occurrenceCount:term.occurrences.count,
            sourceKind:kind,reasonKind:top?.reasonKind,status:state,risk:risk,source:source,llt:llt.map(CodingName.init),pt:pt.map(CodingName.init),soc:soc.map(CodingName.init),
            sameNameCodes:namesakes.map(\.code),samePTDuplicateCount:namesakes.filter { $0.parentPT == pt?.code && $0.primarySOC == soc?.code }.count,change:diff?.category)
        if let old = rows.updateValue(row,forKey:id) { counts[row.domain,default:[:]][old.status,default:0] -= 1 }
        counts[row.domain,default:[:]][state,default:0] += 1
        viewRevision &+= 1
        let (index,domainIndex) = positions[id]!
        return CodingRowDelta(row:row,index:index,domainIndex:domainIndex,revision:viewRevision,decision:decision,
                              summary:summary,counts:counts[row.domain]!)
    }

    public func summaries(scope:CodingScope) -> [CodingRowSummary] {
        prepareRows()
        return listing.terms.compactMap { scope.contains($0) ? rows[$0.id] : nil }
    }

    public func statistics(scope:CodingScope) -> [CodingStatus:Int] {
        prepareRows()
        switch scope {
        case .domain(let domain): return counts[domain] ?? [:]
        case .all: return counts.values.reduce(into:[:]) { $0.merge($1,uniquingKeysWith:+) }
        case .positions: return effectiveOccurrenceSnapshot(scope:scope).reduce(into:[:]) { $0[$1.row.status,default:0] += 1 }
        case .ids(let ids): return ids.compactMap { rows[$0] }.reduce(into:[:]) { $0[$1.status,default:0] += 1 }
        }
    }

    public func detail(id:String, lltCode:UInt32? = nil, position:OccurrenceKey? = nil,
                       sheetName:String? = nil) throws -> CodingRowDetail {
        try requireCurrentDictionary()
        prepareRows()
        guard var row = rows[id], let term = termsByID[id], var decision = decisions[id] else {
            throw CodingError.invalidTerm
        }
        var mixed = false
        var detailTerm = term
        if position != nil || sheetName != nil || overrides.values.contains(where: { $0.decision.termID == id }) {
            let group = effectiveOccurrenceSnapshot(scope:.ids([id])).filter {
                (position == nil || OccurrenceKey($0.occurrence) == position) &&
                (sheetName == nil || $0.occurrence.sheet == sheetName)
            }
            guard let first = group.first else { throw CodingError.invalidTerm }
            detailTerm = ListingTerm(id:id,rawTerm:term.rawTerm,codingType:term.codingType,occurrences:group.map(\.occurrence))
            mixed = group.contains { $0.row.status != first.row.status || $0.row.llt != first.row.llt }
            if mixed {
                guard let summary = uniqueRows(sheetName:sheetName).first(where: { $0.id == id }) else { throw CodingError.invalidTerm }
                row = summary
                decision = CodingDecision(termID:id,state:.pending,lltCode:nil,ptCode:nil,primarySOCCode:nil,note:"",updatedAt:decision.updatedAt)
            } else {
                row = first.row
                if let entry = overrides[OccurrenceKey(first.occurrence)] { decision = entry.decision }
            }
        }
        let llt = (mixed ? nil : (position != nil ? row.llt?.code : lltCode ?? row.llt?.code)).flatMap { reader.term(code:$0,level:.llt) }
        return CodingRowDetail(summary:row,item:CodingItem(term:detailTerm,suggestion:mixed ? nil : suggestions[id],decision:decision,diff:diffs[id]),
            ai:mixed || decision.state != .pending ? nil : aiResults[id],paths:llt.map { reader.paths(for:$0) } ?? [],smqs:llt.map { reader.smqMembershipSummaries(for:$0) } ?? [])
    }

    private func exportSnapshot(_ scope:CodingScope) throws -> CodingSnapshot {
        prepareRows()
        let items = effectiveOccurrenceSnapshot(scope:scope).map { effective -> CodingItem in
            let id = effective.row.id, source = termsByID[id]!
            let term = ListingTerm(id:id,rawTerm:source.rawTerm,codingType:source.codingType,occurrences:[effective.occurrence])
            return CodingItem(term:term,suggestion:suggestions[id],decision:effective.decision,diff:diffs[id])
        }
        try CSVExporter.validatePositions(items,scope:scope)
        let c = Dictionary(grouping:items,by: { $0.decision.state }).mapValues(\.count)
        let summary = CodingSummary(totalTerms:Set(items.map { $0.term.id }).count,occurrenceCount:items.reduce(0){$0+$1.term.occurrences.count},
            pending:c[.pending,default:0],accepted:c[.accepted,default:0],modified:c[.modified,default:0],rejected:c[.rejected,default:0],
            querySplit:c[.querySplit,default:0],eligibleExact:0,withWarnings:c[.pending,default:0])
        let sheets = Set(items.flatMap { $0.term.occurrences.map(\.sheet) })
        return CodingSnapshot(sourceFilename:listing.sourceFilename,dictionary:dictionary,status:status,columnOverrides:listing.columnOverrides,
                              selectedMetaColumns:listing.selectedMetaColumns.filter { sheets.contains($0.sheetName) },items:items,summary:summary,diffSummary:nil)
    }

    public func clearAutomaticCache() {
        generation += 1
        cancelRequests()
        suggestions.removeAll(); aiResults.removeAll(); savedMatches.removeAll(); decisionConflicts.removeAll()
        exactCount = 0; warningCount = 0; pageCache.removeAll()
        for id in positions.keys { updateRow(id) }
    }

    private static func safeAI(_ ai:AIRecommendation,raw:String,domain:CodingType,hits:[SearchHit],reader:Mdx2Reader) -> Bool {
        guard let (llt,pt,soc) = try? validatedCodes(llt:ai.llt.code,pt:ai.llt.parentPT,reader:reader),
              !ai.recallWarning, !SearchEngine.negated(raw), nonCurrentSource(raw,reader:reader) == nil,
              ClinicalLinguistics.compoundSegments(raw,reader:reader).isEmpty,
              !hits.contains(where:{ $0.clinicalWarning?.type == .crossSOC || ($0.term.code == llt.code && $0.clinicalWarning != nil) }),
              !hits.contains(where:{ $0.score >= 90 && $0.term.primarySOC != soc.code }) else { return false }
        guard ClinicalLinguistics.preservesQualifiers(raw, llt:llt.zh, pt:pt.zh,
                                                     english:[llt.en,pt.en],domain:domain) else { return false }
        let name = llt.zh.isEmpty ? llt.en : llt.zh
        return !reader.table.ids("raw:"+name).compactMap { reader.term(at:Int($0)) }.contains {
            $0.level == .llt && $0.current && ($0.parentPT != pt.code || $0.primarySOC != soc.code)
        }
    }

    @discardableResult
    public func acceptDisplayed(id:String,expectedLLT:UInt32) throws -> CodingRowDelta {
        try requireCurrentDictionary()
        prepareRows()
        guard let row = rows[id], row.llt?.code == expectedLLT, row.risk != .p0, row.risk != .p1,
              decisions[id]?.state == .pending else { throw CodingError.invalidDecision("编码已变化或存在冲突，请重新核对。") }
        return try applyDecision(termID:id,input:.init(state:.accepted,lltCode:expectedLLT,ptCode:row.pt?.code,note:decisions[id]?.note ?? ""))
    }

    public func requestAI(id:String,client:LLMClient) async throws -> CodingRowDelta? {
        guard client.enabled else { return nil }
        try requireCurrentDictionary()
        prepareRows()
        try listing.validateColumnRoles()
        guard let term = termsByID[id], let decision = decisions[id] else { throw CodingError.invalidTerm }
        guard decision.state == .pending, rows[id]?.risk != .p0, rows[id]?.risk != .p1,
              rows[id]?.sourceKind != .saved, rows[id]?.sourceKind != .ambiguous else { return nil }
        let ticket = generation
        if suggestions[id] == nil {
            var options = SearchOptions()
            options.levels = [.llt]; options.includeSMQ = false; options.limit = 12
            let result = SearchEngine(reader:reader).search(term.rawTerm,options:options)
            guard Self.nonCurrentSource(term.rawTerm,reader:reader) == nil, result.compoundAlert == nil else { return nil }
            suggestions[id] = result
            if eligible(id) { exactCount += 1 }
            if warned(id) { warningCount += 1 }
            updateRow(id)
        }
        guard let hits = suggestions[id]?.hits, rows[id]?.sourceKind != .ambiguous else { return nil }
        let token = UUID()
        requests[id]?.cancel()
        let task = Task { [reader] in
            try await client.recommend(rawTerm:term.rawTerm,domain:term.codingType,hits:hits,reader:reader)
        }
        requests[id] = task
        requestIDs[id] = token
        defer { if requestIDs[id] == token { requests[id] = nil; requestIDs[id] = nil } }
        let recommendation = try await withTaskCancellationHandler(operation:{ try await task.value }, onCancel:{ task.cancel() })

        try Task.checkCancellation()
        guard ticket == generation, requestIDs[id] == token else { throw CodingError.superseded }
        guard recommendation != nil, decisions[id] == decision else { return nil }
        aiResults[id] = recommendation
        return updateRow(id)
    }

    private func eligibleRows(_ id: String) -> Int {
        guard rows[id]?.triage == .aiPending, decisions[id]?.state == .pending,
              requests[id] == nil, suggestions[id] != nil else { return 0 }
        return termsByID[id]?.occurrences.filter { overrides[OccurrenceKey($0)] == nil }.count ?? 0
    }
    public var aiEligibleIDs: [String] { listing.terms.map(\.id).filter { eligibleRows($0) > 0 } }

    @discardableResult
    public func supplementAI(
        _ client: LLMClient, confirmed: Bool = false, onlyIDs: Set<String>? = nil,
        pipeline: CodingPipeline? = nil,
        onBatch: @escaping @MainActor @Sendable ([CodingRowDelta], AIBatchProgress) -> Void = { _,_ in },
        onUpdate: @escaping @MainActor @Sendable (CodingRowDelta?, SuggestionProgress) -> Void = { _,_ in }
    ) async throws -> AIBatchResult {
        try requireCurrentDictionary()
        guard client.enabled else { lastAIBatch = .unconfigured; return .unconfigured }
        guard batchTask == nil else { throw CodingError.superseded }
        let task = Task { try await runPackets(client,confirmed:confirmed,onlyIDs:onlyIDs,pipeline:pipeline,onBatch:onBatch,onUpdate:onUpdate) }
        batchTask = task
        defer { batchTask = nil }
        return try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
    }

    private func runPackets(_ client: LLMClient,confirmed:Bool,onlyIDs:Set<String>?,pipeline:CodingPipeline?,
        onBatch: @escaping @MainActor @Sendable ([CodingRowDelta], AIBatchProgress) -> Void,
        onUpdate: @escaping @MainActor @Sendable (CodingRowDelta?, SuggestionProgress) -> Void
    ) async throws -> AIBatchResult {
        try Task.checkCancellation()
        try requireCurrentDictionary()
        try listing.validateColumnRoles()
        let ticket = generation, ids = aiEligibleIDs.filter { onlyIDs?.contains($0) ?? true }
        var result = AIBatchResult()
        guard !ids.isEmpty else { lastAIBatch = result; return result }
        let start = ProcessInfo.processInfo.systemUptime
        let epoch = try await client.authorizeBatch(confirmed:confirmed)
        try Task.checkCancellation()
        guard generation == ticket else { throw CodingError.superseded }
        typealias Job = BatchScheduler.Item
        typealias Packet = BatchScheduler.Packet
        let model = client.preset.model
        var scheduler = BatchScheduler(model:model,policy:client.batchPolicy)
        let inputs = ids.enumerated().compactMap { i,id -> Job? in
            guard eligibleRows(id) > 0, let term = termsByID[id], term.rawTerm.utf8.count <= 4096 else { result.skippedIDs.append(id); return nil }
            return Job(id,id:String(i+1),domain:termsByID[id]!.codingType.rawValue,raw:termsByID[id]!.rawTerm,
                decision:decisions[id]!,hits:suggestions[id]!.hits,reader:reader)
        }
        var queue = [Packet]()
        var deltas = [CodingRowDelta](), filled = 0, last = -1.0, delivered = false
        func flush(_ force: Bool) async {
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            guard force || (!delivered && !deltas.isEmpty) || elapsed-last >= 0.15 else { return }
            if !deltas.isEmpty { delivered = true }
            last = elapsed
            let count = result.matched + result.attention + result.failed + result.skipped
            let progress = AIBatchProgress(completedUnique:count,totalUnique:ids.count,backfilledRows:filled,elapsedSeconds:elapsed)
            let changes = deltas
            deltas.removeAll()
            await onBatch(changes,progress)
            await MainActor.run {
                let p = SuggestionProgress(completed:count,total:ids.count)
                if changes.isEmpty { onUpdate(nil,p) }
                for change in changes { onUpdate(change,p) }
            }
        }
        await flush(true)
        func elapsedMS() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        #if INTERNAL_DGX
        struct Check: Sendable {
            let job: Job, question: JudgeItem, hits: [SearchHit], origin: FastTriageEvidence.Origin
            let pool: [Candidate]
        }
        var triage = [Check](), keywords = [Check](), direct = [Job]()
        var initialChoices = [Check](), recalledChoices = [Check]()
        func check(_ item:Job) -> Check? {
            guard let pipeline, pipeline.hasJudge, pipeline.stage2 === client, mode == .coding,
                  let term = termsByID[item.key], term.rawTerm == item.input.term,
                  !term.occurrences.contains(where:{ submitted[OccurrenceKey($0)] != nil })
            else { return nil }
            var source = item
            var origin: FastTriageEvidence.Origin = item.input.round == 2 ? .keyword : .local
            if item.input.candidates.isEmpty && pipeline.usesClef && item.input.round == 1 {
                let hits = NarrativeRecall.hits(term.rawTerm,reader:reader)
                source = Job(item.key,id:item.input.id,domain:item.input.domain,raw:term.rawTerm,
                             decision:item.decision,hits:hits,reader:reader)
                origin = .narrative
            }
            var seen = Set<UInt32>()
            let candidates = source.input.candidates.compactMap { triple -> Candidate? in
                guard triple.count == 3, let code = UInt32(triple[0]), seen.insert(code).inserted else { return nil }
                return Candidate(code:code,name:triple[1],pt:triple[2])
            }
            guard !candidates.isEmpty else { return nil }
            let question = JudgeItem(id:item.input.id,term:term.rawTerm,domain:term.codingType,
                                     candidates:pipeline.usesClef ? Array(candidates.prefix(1)) : candidates)
            if pipeline.usesClef && ((try? Clef2Stage1Judge.body([question]).count) ?? Int.max) > 1250 { return nil }
            return Check(job:item,question:question,hits:source.hits,origin:origin,pool:candidates)
        }
        for item in inputs {
            try Task.checkCancellation()
            if let entry = check(item) {
                if entry.origin == .narrative { result.metrics.narrativeRecovered += 1 }
                triage.append(entry)
            } else { direct.append(item) }
        }
        queue = scheduler.pack(direct)
        #else
        queue = scheduler.pack(inputs)
        #endif
        enum Response {
            case packet(Packet, LLMClient.PacketResponse)
            case eligible(Packet)
            #if INTERNAL_DGX
            case judged([Check], Int, CodingPipeline.Selection?)
            #endif
            case refresh
        }
        do {
            try await withThrowingTaskGroup(of:Response.self) { group in
                var active = 0, stopped = false, waiting = 0, refreshing = false
                #if INTERNAL_DGX
                var judging = false, cursor = 0
                #endif
                var sentFirst = Set<String>(), sentSecond = Set<String>()
                while true {
                    #if INTERNAL_DGX
                    let preprocessing = judging || cursor < triage.count || !keywords.isEmpty || !initialChoices.isEmpty || !recalledChoices.isEmpty
                    #else
                    let preprocessing = false
                    #endif
                    if queue.isEmpty && active == 0 && waiting == 0 && !preprocessing { break }
                    try Task.checkCancellation()
                    guard generation == ticket else { throw CodingError.superseded }
                    #if INTERNAL_DGX
                    let drain = active == 0 && waiting == 0 && queue.isEmpty
                    if !judging, let pipeline, cursor < triage.count || !initialChoices.isEmpty ||
                        keywords.count >= 12 || recalledChoices.count >= 12 ||
                        (drain && (!keywords.isEmpty || !recalledChoices.isEmpty)) {
                        let batch: [Check]
                        if cursor < triage.count {
                            let end = min(cursor + 12, triage.count)
                            batch = Array(triage[cursor..<end])
                            cursor = end
                            result.metrics.singleItems += batch.filter { $0.origin == .local && $0.pool.count == 1 }.count
                        } else if !initialChoices.isEmpty {
                            batch = Array(initialChoices.prefix(12))
                            initialChoices.removeFirst(batch.count)
                        } else if recalledChoices.count >= 12 || keywords.isEmpty {
                            batch = Array(recalledChoices.prefix(12))
                            recalledChoices.removeFirst(batch.count)
                        } else {
                            batch = Array(keywords.prefix(12))
                            keywords.removeFirst(batch.count)
                        }
                        if batch.first?.origin == .keyword {
                            result.metrics.keywordPackets += 1
                            result.metrics.keywordItems += batch.count
                        }
                        judging = true
                        result.metrics.stage1Packets += 1
                        result.metrics.stage1Items += batch.count
                        let began = elapsedMS()
                        if result.metrics.stage1StartMS == nil { result.metrics.stage1StartMS = began }
                        let dictionary = self.dictionary
                        group.addTask {
                            let choices = try await pipeline.selectPacket(batch.map(\.question), dictionary:dictionary)
                            return .judged(batch, began, choices)
                        }
                    }
                    #endif
                    while !queue.isEmpty && active < scheduler.limit {
                        var packet = queue.removeFirst()
                        let pending = packet.items.filter { item in
                            if eligibleRows(item.key) > 0 && decisions[item.key] == item.decision { return true }
                            result.skippedIDs.append(item.key)
                            return false
                        }
                        if pending.isEmpty { continue }
                        packet = Packet(items:pending,retry:packet.retry,fallback:packet.fallback,splitRetry:packet.splitRetry)
                        if packet.items[0].input.round == 1 {
                            result.metrics.firstPackets += 1
                            sentFirst.formUnion(pending.map(\.key))
                            result.metrics.firstItems = sentFirst.count
                        } else {
                            result.metrics.secondPackets += 1
                            sentSecond.formUnion(pending.map(\.key))
                            result.metrics.secondItems = sentSecond.count
                        }
                        if result.metrics.stage2StartMS == nil { result.metrics.stage2StartMS = elapsedMS() }
                        active += 1
                        result.metrics.peak = max(result.metrics.peak,active)
                        let prompt = try packet.prompt()
                        group.addTask { [packet] in
                            .packet(packet, await client.packet(prompt,ticket:epoch))
                        }
                    }
                    #if INTERNAL_DGX
                    if active == 0 && waiting == 0 && !judging { continue }
                    #else
                    if active == 0 && waiting == 0 { continue }
                    #endif
                    guard let event = try await group.next() else { break }
                    try Task.checkCancellation()
                    guard ticket == generation else { throw CodingError.superseded }
                    let packet: Packet, response: LLMClient.PacketResponse
                    switch event {
                    #if INTERNAL_DGX
                    case .judged(let batch, let began, let choices):
                        judging = false
                        let end = elapsedMS()
                        result.metrics.stage1EndMS = end
                        if batch.first?.origin == .keyword { result.metrics.keywordJudgeMS += end - began }
                        else { result.metrics.initialJudgeMS += end - began }
                        let recalled = batch.first?.origin == .keyword
                        let multi = batch[0].question.candidates.count > 1
                        var step = recalled ? (multi ? result.metrics.recalledChoice : result.metrics.recalledTop)
                                            : (multi ? result.metrics.initialChoice : result.metrics.initialTop)
                        step.items += batch.count
                        step.packets += 1
                        step.milliseconds += end - began
                        var remaining = [Job]()
                        for entry in batch {
                            let item = entry.job, id = item.key
                            guard eligibleRows(id) > 0, decisions[id] == item.decision,
                                  !decisionConflicts.contains(id), reviewHolds[id] == nil
                            else { result.skippedIDs.append(id); continue }
                            if choices?.reconsider.contains(item.input.id) == true {
                                let representatives = Clef2Stage1Judge.representatives(entry.pool, reader:reader)
                                if representatives.count > 1 {
                                    let question = JudgeItem(id:item.input.id,term:entry.question.term,
                                        domain:entry.question.domain,candidates:representatives)
                                    if ((try? Clef2Stage1Judge.body([question]).count) ?? Int.max) <= 1250 {
                                        let next = Check(job:item,question:question,hits:entry.hits,origin:entry.origin,pool:[])
                                        if recalled { recalledChoices.append(next) } else { initialChoices.append(next) }
                                        continue
                                    }
                                } else if entry.pool.count > 1 { step.samePTSkipped += 1 }
                                else { step.singleSkipped += 1 }
                            }
                            guard let choice = choices?.accepted[item.input.id],
                                  let rank = entry.question.candidates.firstIndex(where:{ $0.code == choice.code }),
                                  let (term,_,_) = try? Self.validatedCodes(llt:choice.code,pt:nil,reader:reader)
                            else { remaining.append(item); continue }
                            var ai = AIRecommendation(llt:term,confidence:choice.confidence,rationale:"",modelName:"快速初判",
                                firstTokenMS:0,totalMS:end-began,recallWarning:false,fastPass:true)
                            let raw = entry.question.term
                            guard Self.safeAI(ai,raw:raw,domain:entry.question.domain,hits:entry.hits,reader:reader),
                                  Self.safeAI(ai,raw:raw,domain:entry.question.domain,hits:suggestions[id]?.hits ?? [],reader:reader)
                            else { remaining.append(item); continue }
                            if let split = choice.split {
                                ai.fastEvidence = FastTriageEvidence(origin:entry.origin,rank:rank+1,
                                    candidateCount:entry.question.candidates.count,margin:choice.margin,split:split)
                            }
                            filled += eligibleRows(id)
                            aiResults[id] = ai
                            deltas.append(updateRow(id))
                            result.matched += 1
                            result.metrics.stage1FastPass += 1
                            step.passed += 1
                        }
                        if recalled {
                            if multi { result.metrics.recalledChoice = step } else { result.metrics.recalledTop = step }
                        } else {
                            if multi { result.metrics.initialChoice = step } else { result.metrics.initialTop = step }
                        }
                        if choices == nil {
                            remaining.append(contentsOf:initialChoices.map(\.job))
                            remaining.append(contentsOf:recalledChoices.map(\.job))
                            initialChoices.removeAll()
                            recalledChoices.removeAll()
                            result.metrics.stage1Fallback = true
                            remaining.append(contentsOf:triage[cursor...].map(\.job))
                            remaining.append(contentsOf:keywords.map(\.job))
                            keywords.removeAll()
                            cursor = triage.count
                        }
                        if stopped { result.skippedIDs.append(contentsOf:remaining.map(\.key)) }
                        else {
                            scheduler.enqueue(remaining.filter { $0.input.round == 2 },round:2,into:&queue)
                            scheduler.enqueue(remaining.filter { $0.input.round == 1 },round:1,into:&queue)
                        }
                        if !deltas.isEmpty { await flush(true) }
                        continue
                    #endif
                    case .refresh:
                        refreshing = false
                        if !deltas.isEmpty { await flush(true) }
                        continue
                    case .eligible(let retry):
                        waiting -= 1
                        if stopped { result.skippedIDs.append(contentsOf:retry.items.map(\.key)) }
                        else { queue.insert(retry,at:0) }
                        continue
                    case .packet(let sent, let received):
                        packet = sent
                        response = received
                    }
                    active -= 1
                    try Task.checkCancellation()
                    guard ticket == generation else { throw CodingError.superseded }
                    var answers = [String:BatchScheduler.Answer]()
                    if let first = response.firstMS { result.metrics.firstTokenMS.append(first) }
                    result.metrics.packetMS.append(response.durationMS)
                    switch response.result {
                    case .success(let data):
                        answers = BatchScheduler.answers(data)
                        if !answers.isEmpty { scheduler.success() }
                    case .failure(let error):
                        guard let failure = error as? LLMClient.Failure else { throw error }
                        if failure == .truncated { result.metrics.truncations += 1 }
                        else { result.metrics.requestErrors += 1 }
                        if !stopped, case .http(let n) = failure, [503,504,429].contains(n),
                           let delay = scheduler.delay(retry:packet.retry) {
                            result.metrics.backoffs += 1
                            let nextEligibleAt = ContinuousClock.now.advanced(by: .seconds(delay))
                            var retry = packet
                            retry.retry += 1
                            waiting += 1
                            group.addTask { [retry] in
                                try await Task.sleep(until: nextEligibleAt, clock: .continuous)
                                return .eligible(retry)
                            }
                            continue
                        }
                        let retryTimeout = (client.preset.usesFlash || model == "deepseek") &&
                            [.connectionTimeout, .firstTimeout, .idleTimeout, .totalTimeout].contains(failure)
                        if !retryTimeout && ![.invalid,.truncated,.tooLarge,.verification].contains(failure) {
                            result.failedIDs.append(contentsOf:packet.items.map(\.key))
                            result.firstError = failure.localizedDescription
                            result.diagnostic = failure.diagnostic
                            stopped = true
                            result.skippedIDs.append(contentsOf:queue.flatMap { $0.items.map(\.key) })
                            queue.removeAll()
                            continue
                        }
                    }
                    var bad = [Job](), second = [Job]()
                    for item in packet.items {
                        let id = item.key, input = item.input, count = eligibleRows(id)
                        guard count > 0, decisions[id] == item.decision else { result.skippedIDs.append(id); continue }
                        guard let a = answers[input.id] else { bad.append(item); continue }
                        if let reason = a.hold {
                            reviewHolds[id] = reason
                            deltas.append(updateRow(id))
                            if a.needsSplit == true { result.metrics.splitHolds += 1 }
                            result.metrics.manualHolds += 1
                            if input.round == 1 { result.metrics.firstManualHolds += 1 }
                            result.skippedIDs.append(id)
                            continue
                        }
                        if a.lltCode == nil && a.keyword == nil { result.skippedIDs.append(id); continue }
                        if let keyword = a.keyword {
                            guard !stopped, input.round == 1 else { result.skippedIDs.append(id); continue }
                            var options = SearchOptions()
                            options.levels = [.llt]; options.includeSMQ = false; options.limit = 12
                            let recall = SearchEngine(reader:reader).search(keyword,options:options)
                            let next = Job(id,id:input.id,domain:input.domain,raw:input.term,decision:item.decision,
                                           hits:recall.hits,reader:reader,round:2)
                            guard recall.compoundAlert == nil, !next.input.candidates.isEmpty else { result.skippedIDs.append(id); continue }
                            #if INTERNAL_DGX
                            if pipeline?.usesClef == true, !result.metrics.stage1Fallback, let entry = check(next) {
                                keywords.append(entry)
                            } else { second.append(next) }
                            #else
                            second.append(next)
                            #endif
                            continue
                        }
                        guard let code = a.lltCode, input.candidates.contains(where: { $0.first == code }),
                              let (term,_,_) = try? Self.validatedCodes(llt:UInt32(code),pt:nil,reader:reader)
                        else { bad.append(item); continue }
                        let warning = item.hits.contains {
                            ($0.term.code == term.code && $0.clinicalWarning != nil) ||
                            $0.clinicalWarning?.type == .crossSOC || ($0.score >= 90 && $0.term.primarySOC != term.primarySOC)
                        }
                        aiResults[id] = AIRecommendation(llt:term,confidence:a.confidence,
                            rationale:String(sanitizedVerbatim(a.rationale ?? "").prefix(240)),modelName:model,
                            firstTokenMS:response.firstMS ?? 0,totalMS:response.durationMS,recallWarning:warning || input.term != termsByID[id]?.rawTerm)
                        let delta = updateRow(id)
                        deltas.append(delta)
                        filled += count
                        if input.round == 1 { result.metrics.firstWrites += 1 } else { result.metrics.secondWrites += 1 }
                        if delta.row.sourceKind == .aiMatch { result.matched += 1 }
                        else { result.attention += 1 }
                    }
                    if !bad.isEmpty {
                        if packet.fallback || stopped {
                            result.failedIDs.append(contentsOf:bad.map(\.key))
                            result.firstError = result.firstError ?? LLMClient.Failure.verification.localizedDescription
                        } else {
                            if case .success = response.result { result.metrics.validationSplits += 1 }
                            result.metrics.splits += 1
                            let mid = bad.count/2
                            for part in [bad.prefix(mid),bad.dropFirst(mid)] where !part.isEmpty {
                                queue.append(Packet(items:Array(part),retry:packet.retry,fallback:part.count == 1,splitRetry:true))
                            }
                        }
                    }
                    // Round two competes for the very next free slot.
                    if !second.isEmpty { queue.insert(contentsOf: scheduler.pack(second), at: 0) }
                    await flush(false)
                    if !deltas.isEmpty && !refreshing {
                        refreshing = true
                        let due = max(0, start + last + 0.15 - ProcessInfo.processInfo.systemUptime)
                        group.addTask {
                            try await Task.sleep(for: .seconds(due))
                            return .refresh
                        }
                    }
                }
                group.cancelAll()
            }
        } catch {
            if generation == ticket { await flush(true); lastAIBatch = result }
            throw error
        }
        try Task.checkCancellation()
        guard generation == ticket else { throw CodingError.superseded }
        await flush(true)
        lastAIBatch = result
        return result
    }
}

extension CodingSession {
    public func makeCodingAudit() async throws -> AuditEngine {
        try requireCurrentDictionary()
        if !submitted.isEmpty { return AuditEngine(session:self,rows:reviewRows,reader:reader) }
        let effective = effectiveOccurrenceSnapshot(), ticket = generation, revision = viewRevision
        let task = Task.detached { [reader,batchID] in try AuditCheck.coded(effective,reader:reader,batch:batchID) }
        let audit = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
        guard generation == ticket, revision == viewRevision else { throw CodingError.superseded }
        return AuditEngine(session:self,rows:audit,reader:reader)
    }
    public func bindOriginal(_ source: ListingExtraction) throws {
        try requireCurrentDictionary()
        guard let fingerprint, source.source?.fingerprint == fingerprint, source.columnOverrides == listing.columnOverrides,
              source.selectedMetaColumns == listing.selectedMetaColumns, source.terms == listing.terms
        else { throw CodingError.invalidDraft("原文件指纹、位置或原话不一致，请重新导入。") }
        try source.validateColumnRoles()
        let inspection = try AuditCheck.inspect(source,reader:reader,batch:batchID,bindings:groups)
        if !groups.isEmpty && groups != inspection.1 { throw PrivateFile.invalid }
        groups = inspection.1
        if submitted.isEmpty && !inspection.0.isEmpty {
            submitted = Dictionary(uniqueKeysWithValues:inspection.0.map { ($0.id.key,$0) })
            mode = .review
        }
        listing = source
        viewRevision &+= 1
    }

    @discardableResult
    public func applyDecision(termID:String,input:DecisionInput,scope:RowOverrideScope,expectedRevision:UInt64? = nil) throws -> RowEditResult {
        guard expectedRevision == nil || expectedRevision == viewRevision else { throw CodingError.superseded }
        switch scope {
        case .allMatchingInSheet(let name,let id,let replace):
            guard id == termID else { throw CodingError.invalidTerm }
            let sole = input.state == .modified && termsByID[id]?.occurrences.filter { $0.sheet == name }.count == 1
            return try applyGroupDecision(termIDs:[id], sheets:[name], overwriteExistingExceptions:replace || sole,
                                          input:input, expected:revisionToken)
        case .singleRow(let name,let row):
            let matches = termsByID[termID]?.occurrences.filter { $0.sheet == name && $0.row == row } ?? []
            guard matches.count == 1 else { throw CodingError.invalidTerm }
            return try commitRows([(OccurrenceKey(matches[0]),termID)],input:input,single:true,
                                  skipped:0,preserved:[],expected:revisionToken)
        }
    }

    public func applyRowBatch(_ targets:[RowDecisionTarget], input:DecisionInput, expected:CodingRevision) throws -> RowEditResult {
        try check(expected)
        guard let key = targets.first?.key, Set(targets.map(\.key)).count == targets.count,
              listing.columnOverrides.contains(where: { $0.sheetName == key.sheet && $0.columnIndex == key.column }),
              let table = listing.sheetStore?.sheets.first(where: { $0.sheetName == key.sheet })
        else { throw CodingError.invalidTerm }
        let rows = Dictionary(uniqueKeysWithValues:table.rows.map { ($0.originalRowNumber,$0) })
        var valid = [(OccurrenceKey,String)]()
        for target in targets {
            let k = target.key
            guard k.sheet == key.sheet, k.column == key.column, let row = rows[k.row],
                  row.termIDs[k.column] == target.termID else { throw CodingError.invalidTerm }
            if let id = target.termID { valid.append((k,id)) }
        }
        return try commitRows(valid,input:input,single:true,skipped:targets.count-valid.count,preserved:[],expected:expected)
    }

    public func applyGroupDecision(termIDs:Set<String>, sheets:Set<String>, overwriteExistingExceptions:Bool,
                                   input:DecisionInput, expected:CodingRevision) throws -> RowEditResult {
        try check(expected)
        guard !sheets.isEmpty, sheets.isSubset(of:Set(listing.columnOverrides.map(\.sheetName))),
              input.state != .accepted || termIDs.count == 1 else { throw CodingError.invalidTerm }
        var selected = [(OccurrenceKey,String)](), preserved = [(OccurrenceKey,String)]()
        for id in termIDs {
            guard let term = termsByID[id] else { throw CodingError.invalidTerm }
            let matches = term.occurrences.filter { sheets.contains($0.sheet) }
            guard !matches.isEmpty else { throw CodingError.invalidTerm }
            for occurrence in matches {
                let key = OccurrenceKey(occurrence)
                if !overwriteExistingExceptions && overrides[key]?.isException == true {
                    preserved.append((key,id))
                } else { selected.append((key,id)) }
            }
        }
        return try commitRows(selected,input:input,single:false,skipped:0,preserved:preserved,expected:expected)
    }

    private func commitRows(_ selected:[(OccurrenceKey,String)], input:DecisionInput, single:Bool,
                            skipped:Int, preserved:[(OccurrenceKey,String)], expected:CodingRevision) throws -> RowEditResult {
        try check(expected)
        if input.state == .modified && substantiveRationale(from:input.note).isEmpty {
            throw CodingError.invalidDecision("人工改码请填写审阅依据。")
        }
        var staged = overrides, changed = 0, validated = [String:CodingDecision]()
        for (key,id) in selected {
            try checkReview(key,input)
            if validated[id] == nil { validated[id] = try makeDecision(termID:id,input:input) }
            guard let decision = validated[id] else { throw CodingError.invalidTerm }
            let prior = overrides[key]
            if input.state == .pending {
                guard prior != nil else { continue }
                if single, let inherited = prior?.inherited {
                    staged[key] = ScopedDecision(key:key,decision:inherited,isException:false)
                } else { staged.removeValue(forKey:key) }
            } else {
                if input.state == .accepted {
                    guard prior == nil, decisions[id]?.state == .pending, rows[id]?.llt?.code == input.lltCode,
                          rows[id]?.risk != .p0, rows[id]?.risk != .p1 else { throw CodingError.invalidTerm }
                }
                if let prior, prior.isException == single, prior.decision.state == decision.state,
                   prior.decision.lltCode == decision.lltCode, prior.decision.note == decision.note { continue }
                var entry = ScopedDecision(key:key,decision:decision,isException:single)
                if single { entry.inherited = prior?.isException == true ? prior?.inherited : prior?.decision }
                staged[key] = entry
            }
            changed += 1
        }
        guard changed > 0 else { throw CodingError.invalidDecision("没有可更新的位置，空原话 \(skipped) 行，保留特例 \(preserved.count) 行。") }
        for (key,id) in preserved where validated[id] != nil {
            staged[key]?.inherited = input.state == .pending ? nil : validated[id]
        }
        try check(expected)
        try Task.checkCancellation()
        rememberRows(Set((selected + preserved).map { $0.0 }))
        overrides = staged
        markScopedEdit()
        return RowEditResult(changed:changed,skippedBlank:skipped,preservedExceptions:preserved.count)
    }
    private func markScopedEdit() {
        editRevision &+= 1; viewRevision &+= 1
        unsaved.update(true); pageCache.removeAll()
    }
    public func undoRowOverride(expected: CodingRevision? = nil) throws {
        try check(expected ?? revisionToken)
        guard let prior = undoRows.popLast() else { throw CodingError.superseded }
        for key in prior.keys {
            overrides[key] = prior.overrides[key]
            if let id = submitted[key]?.id { unlinked[id] = prior.unlinked[id] }
        }
        markScopedEdit()
    }

    public func effectiveOccurrenceSnapshot(scope:CodingScope = .all) -> [EffectiveOccurrence] {
        prepareRows()
        var output = [EffectiveOccurrence]()
        for term in listing.terms where scope.contains(term) {
            let id = term.id, base = rows[id]!
            var group = decisions[id]!
            if base.status == .matched && group.state == .pending {
                group = CodingDecision(termID:id,state:.accepted,lltCode:base.llt?.code,ptCode:base.pt?.code,
                    primarySOCCode:base.soc?.code,note:savedMatches[id]?.rationale ?? "",updatedAt:group.updatedAt)
                group.automaticSource = base.source
            }
            for o in term.occurrences {
                if case .positions(let keys, _) = scope, !keys.contains(OccurrenceKey(o)) { continue }
                let entry = overrides[OccurrenceKey(o)]
                var row = base
                if let d = entry?.decision {
                    let state: CodingStatus
                    switch d.state {
                    case .pending: state = .attention
                    case .querySplit: state = .query
                    case .rejected: state = .ignored
                    case .accepted,.modified: state = .adjusted
                    }
                    func name(_ code:UInt32?,_ level:TermLevel) -> CodingName? {
                        code.flatMap { reader.term(code:$0,level:level) }.map(CodingName.init)
                    }
                    row = CodingRowSummary(id:id,domain:term.codingType,rawTerm:term.rawTerm,occurrenceCount:base.occurrenceCount,
                        sourceKind:.manual,reasonKind:nil,status:state,risk:state == .attention ? .p2 : .ok,source:d.state.labelZh,
                        llt:name(d.lltCode,.llt),pt:name(d.ptCode,.pt),soc:name(d.primarySOCCode,.soc),sameNameCodes:[],
                        samePTDuplicateCount:0,change:base.change)
                }
                output.append(.init(occurrence:o,row:row,decision:entry?.decision ?? group,isException:entry?.isException ?? false))
            }
        }
        return output
    }
    public func uniqueRows(sheetName:String? = nil) -> [CodingRowSummary] {
        groupedRows(effectiveOccurrenceSnapshot().filter { sheetName == nil || $0.occurrence.sheet == sheetName })
    }
    private func groupedRows(_ occurrences:[EffectiveOccurrence]) -> [CodingRowSummary] {
        let grouped = Dictionary(grouping:occurrences,by:{ $0.row.id })
        return listing.terms.compactMap { term in
            guard let group = grouped[term.id], let first = group.first?.row else { return nil }
            let mixed = group.contains { $0.row.status != first.status || $0.row.llt != first.llt }
            return CodingRowSummary(id:first.id,domain:first.domain,rawTerm:first.rawTerm,occurrenceCount:group.count,
                sourceKind:mixed ? .conflict:first.sourceKind,reasonKind:first.reasonKind,status:mixed ? .attention:first.status,
                risk:mixed ? .p0:first.risk,source:mixed ? "多种决定":first.source,llt:mixed ? nil:first.llt,
                pt:mixed ? nil:first.pt,soc:mixed ? nil:first.soc,sameNameCodes:first.sameNameCodes,
                samePTDuplicateCount:first.samePTDuplicateCount,change:first.change)
        }
    }
    public func triageCounts(unique:Bool,sheetName:String? = nil) -> [CodingTriageBucket:Int] {
        let summaries = unique ? uniqueRows(sheetName:sheetName) :
            effectiveOccurrenceSnapshot().filter { sheetName == nil || $0.occurrence.sheet == sheetName }.map(\.row)
        return Dictionary(grouping:summaries,by: \.triage).mapValues(\.count)
    }
    public func sheetTables(targetColumns:[String:Int] = [:]) -> [SheetTableModel] {
        sheetTables(targetColumns:targetColumns,rows:effectiveOccurrenceSnapshot())
    }
    private func sheetTables(targetColumns:[String:Int],rows:[EffectiveOccurrence]) -> [SheetTableModel] {
        let effective = Dictionary(uniqueKeysWithValues:rows.map { (OccurrenceKey($0.occurrence),$0) })
        return (listing.sheetStore?.sheets ?? []).map { sheet in
            var table = sheet
            let column = targetColumns[sheet.sheetName] ?? listing.columnOverrides.first { $0.sheetName == sheet.sheetName }?.columnIndex
            table.targetColumnIndex = column
            if let column {
                for i in table.rows.indices {
                    let o = ListingOccurrence(sheet:sheet.sheetName,column:column,row:table.rows[i].originalRowNumber,metadata:[])
                    let entry = effective[OccurrenceKey(o)]
                    let key = OccurrenceKey(o)
                    let original = submitted[key]
                    table.rows[i].submitted = original
                    table.rows[i].findings = original?.findings ?? []
                    table.rows[i].proposed = entry.flatMap { self.proposal($0.row.id) }
                    table.rows[i].effective = entry.flatMap { $0.decision.isSigned ? $0.row : nil }
                    table.rows[i].coding = entry?.row
                    table.rows[i].isException = entry?.isException ?? false
                    if let original, entry == nil, let action = unlinked[original.id] {
                        let codes = try? Self.validatedCodes(llt:action.lltCode,pt:nil,reader:reader)
                        let row = CodingRowSummary(id:"review:\(batchID):\(key.sheet):\(key.column):\(key.row)",
                            domain:original.domain,rawTerm:original.rawTerm,occurrenceCount:1,
                            sourceKind:.manual,reasonKind:nil,status:action.query ? .query : .adjusted,
                            risk:original.risk,source:action.kind.rawValue,llt:codes.map { CodingName($0.0) },
                            pt:codes.map { CodingName($0.1) },soc:codes.flatMap { reader.term(code:$0.2.code,level:.soc).map(CodingName.init) },
                            sameNameCodes:[],samePTDuplicateCount:0,change:nil)
                        table.rows[i].coding = row
                        table.rows[i].effective = codes == nil ? nil : row
                        table.rows[i].isException = action.singleRow ?? true
                    }
                    if let difference = table.rows[i].candidateDifference {
                        table.rows[i].findings.append(.init(risk:.p2,reason:difference.rawValue))
                    } else if original?.risk == .ok && table.rows[i].reviewStatus == .needsReview {
                        table.rows[i].findings.append(.init(risk:.p2,reason:"暂无可比较的建议编码"))
                    }
                }
            }
            table.indexCoding()
            return table
        }
    }
}

extension CodingSession {
    public func exportClinicalExcel(to url:URL,targets:[String:Int] = [:]) async throws -> ExcelExportReceipt {
        try requireCurrentDictionary()
        guard url.isFileURL, url.pathExtension.lowercased() == "xlsx", !FileManager.default.fileExists(atPath:url.path) else {
            throw ListingError.invalidFile("请选择新文件名，不可覆盖已有文件。")
        }
        let rows = effectiveOccurrenceSnapshot(), revision = viewRevision, ticket = generation
        let folder = url.deletingLastPathComponent().appending(path:".meddra-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:folder) }
        let temp = folder.appending(path:"verified.xlsx")
        let task = Task.detached(priority:.userInitiated) { [listing,reader,mode,unlinked] in
            try ClinicalExcelExporter.write(listing,rows:rows,reader:reader,to:temp,targets:targets,mode:mode,unlinked:unlinked)
        }
        let receipt = try await withTaskCancellationHandler(operation:{ try await task.value },onCancel:{ task.cancel() })
        try Task.checkCancellation()
        try requireCurrentDictionary()
        guard revision == viewRevision, ticket == generation else { throw CodingError.superseded }
        guard renamex_np(temp.path,url.path,UInt32(RENAME_EXCL)) == 0 else { throw CocoaError(.fileWriteUnknown) }
        return .init(url:url,sheetCount:receipt.sheetCount,codedRows:receipt.codedRows,blankRows:receipt.blankRows,generatedFromText:receipt.generatedFromText)
    }
}

extension CodingSession {
    public func tableSnapshot(targetColumns:[String:Int]) -> (revision:UInt64,tables:[SheetTableModel],unique:[CodingRowSummary],
        token:CodingRevision, effective:[EffectiveOccurrence], canUndo:Bool, eligible:Int, bySheet:[String:[CodingRowSummary]]) {
        let effective = effectiveOccurrenceSnapshot()
        let tables = sheetTables(targetColumns:targetColumns,rows:effective)
        let scoped = Dictionary(grouping:effective,by:{ $0.occurrence.sheet }).mapValues { groupedRows($0) }
        return (viewRevision,tables,groupedRows(effective),revisionToken,effective,canUndoRowOverride,aiEligibleIDs.count,scoped)
    }
}

extension CodingDecision {
    var isSigned: Bool {
        automaticSource == nil && (state == .accepted || state == .modified) &&
        (!inheritedFromBaseline || (baselineDictionaryVersion != nil && note.hasPrefix("沿用上轮签核")))
    }
}

extension CodingSession {
    public var reviewRows: [AuditRow] {
        submitted.values.sorted { ($0.id.sheet,$0.id.row,$0.id.column) < ($1.id.sheet,$1.id.row,$1.id.column) }
    }

    public func switchMode(_ value: WorkbenchMode, expected: CodingRevision) throws {
        try check(expected)
        guard value != mode else { return }
        cancelRequests()
        generation += 1
        mode = value
        for id in Array(rows.keys) { updateRow(id) }
        markScopedEdit()
    }

    private func checkReview(_ key: OccurrenceKey, _ input:DecisionInput) throws {
        guard let row = submitted[key], let code = input.lltCode,
              code == (row.submittedLLT ?? row.llt?.code) else { return }
        guard row.llt?.code == code, row.risk != .p0, row.risk != .p1 else {
            throw CodingError.invalidDecision("原编码存在冲突，请改码或标记质疑。")
        }
    }

    private func proposal(_ id:String) -> CodingRowSummary? {
        if decisions[id]?.state == .pending { return rows[id] }
        guard let term = termsByID[id], let code = aiResults[id]?.llt.code ?? savedMatches[id]?.lltCode ??
                suggestions[id]?.hits.first?.term.code,
              let (l,p,s) = try? Self.validatedCodes(llt:code,pt:nil,reader:reader) else { return nil }
        return CodingRowSummary(id:id,domain:term.codingType,rawTerm:term.rawTerm,occurrenceCount:term.occurrences.count,
            sourceKind:aiResults[id] == nil ? .local : .aiSuggestion,reasonKind:nil,status:.attention,risk:.p2,
            source:"建议",llt:CodingName(l),pt:CodingName(p),soc:reader.term(code:s.code,level:.soc).map(CodingName.init),sameNameCodes:[],samePTDuplicateCount:0,change:nil)
    }

    func reviewResolutions(_ records:[AuditRow]) -> [ReviewRowID:AuditResolution] {
        var result = unlinked
        for row in records {
            let key = row.id.key
            let id = ListingTerm.key(row.rawTerm,row.domain)
            guard let decision = overrides[key]?.decision ?? decisions[id],
                  decision.isSigned || decision.state == .querySplit else { continue }
            result[row.id] = .init(lltCode:decision.lltCode,kind:decision.state == .querySplit ? .query :
                decision.state == .modified ? .changed : .confirmed,note:decision.note)
        }
        return result
    }

    public func consistency(original:Bool = false) -> [ConsistencyGroup] {
        let records = reviewRows
        return AuditCheck.consistency(rows:records,resolutions:original ? [:] : reviewResolutions(records),reader:reader)
    }

    private func rememberRows(_ keys:Set<OccurrenceKey>) {
        undoRows.append(PriorRows(keys:keys,overrides:overrides,unlinked:unlinked))
        if undoRows.count > 20 { undoRows.removeFirst() }
    }

    public func applyReview(ids:Set<ReviewRowID>, lltCode:UInt32?, note:String = "", expected:CodingRevision) throws {
        try check(expected)
        let records = ids.compactMap { id in submitted[id.key].flatMap { $0.id == id ? $0 : nil } }
        try review(rows:records,count:ids.count,code:lltCode,note:note)
    }

    func review(rows records:[AuditRow],count:Int,code:UInt32?,note:String) throws {
        try requireCurrentDictionary()
        guard !records.isEmpty, records.count == count, Set(records.map(\.domain)).count == 1,
              records.allSatisfy({ $0.id.batch == batchID }) else { throw CodingError.invalidTerm }
        if let code { _ = try Self.validatedCodes(llt:code,pt:nil,reader:reader) }
        var next = overrides, orphan = unlinked
        if count > 1 && records.contains(where:{ overrides[$0.id.key]?.isException == true || (unlinked[$0.id].map { $0.singleRow ?? true } ?? false) }) {
            throw CodingError.invalidDecision("所选行含单行特例，请单独处理或取消选择。")
        }
        for row in records {
            let key = row.id.key
            let original = code != nil && code == (row.submittedLLT ?? row.llt?.code)
            if original && (row.risk == .p0 || row.risk == .p1 || row.llt?.code != code) {
                throw CodingError.invalidDecision("原编码存在冲突，请改码或标记质疑。")
            }
            let id = ListingTerm.key(row.rawTerm,row.domain)
            guard let term = termsByID[id], term.occurrences.contains(where:{ OccurrenceKey($0) == key }) else {
                orphan[row.id] = .init(lltCode:code,kind:code == nil ? .query : original ? .confirmed : .changed,note:note,singleRow:count == 1)
                continue
            }
            let input = DecisionInput(state:code == nil ? .querySplit : original ? .accepted : .modified,lltCode:code,note:note)
            try checkReview(key,input)
            let decision = try makeDecision(termID:id,input:input)
            var entry = ScopedDecision(key:key,decision:decision,isException:count == 1)
            if entry.isException { entry.inherited = next[key]?.isException == true ? next[key]?.inherited : next[key]?.decision }
            next[key] = entry
        }
        try Task.checkCancellation()
        rememberRows(Set(records.map(\.id.key)))
        overrides = next
        unlinked = orphan
        markScopedEdit()
    }

    func clearReview(_ id:ReviewRowID) {
        guard id.batch == batchID, status == .ready, overrides[id.key] != nil || unlinked[id] != nil else { return }
        rememberRows([id.key])
        overrides[id.key] = nil
        unlinked[id] = nil
        markScopedEdit()
    }

    func undoReview(_ id:ReviewRowID) {
        guard id.batch == batchID, status == .ready, let i = undoRows.lastIndex(where:{ $0.keys.contains(id.key) }) else { return }
        overrides[id.key] = undoRows[i].overrides[id.key]
        unlinked[id] = undoRows[i].unlinked[id]
        undoRows[i].keys.remove(id.key)
        if undoRows[i].keys.isEmpty { undoRows.remove(at:i) }
        markScopedEdit()
    }

    private func syncQueries() {
        var pending = [OccurrenceKey:(CodingType,String)]()
        for term in listing.terms {
            for o in term.occurrences {
                let key = OccurrenceKey(o)
                if let d = overrides[key]?.decision ?? decisions[term.id], d.state == .querySplit {
                    pending[key] = (term.codingType,d.note)
                }
            }
        }
        for (id,action) in unlinked where action.query {
            if let domain = submitted[id.key]?.domain { pending[id.key] = (domain,action.note) }
        }
        for (key,(domain,note)) in pending {
            var record = queries[key] ?? StudyQueryRecord(id:UUID(),batchID:batchID,sheetName:key.sheet,
                originalRowNumber:key.row,columnIndex:key.column,domain:domain,events:[])
            if record.events.isEmpty || record.status == .resolved {
                record.events.append(.init(at:Date(),status:record.events.isEmpty ? .open : .reopened,note:note))
            } else if record.events.last?.note != note && record.status != .answered {
                record.events.append(.init(at:Date(),status:record.status,note:note))
            }
            queries[key] = record
        }
        for key in Array(queries.keys) where pending[key] == nil && queries[key]?.status != .resolved {
            queries[key]?.events.append(.init(at:Date(),status:.resolved,note:"已变更处置"))
        }
    }

    public func recordReply(to id:UUID,note:String,expected:CodingRevision) throws {
        try check(expected)
        syncQueries()
        guard let key = queries.first(where:{ $0.value.id == id && $0.value.status != .resolved })?.key,
              !note.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw CodingError.invalidTerm }
        queries[key]?.events.append(.init(at:Date(),status:.answered,note:note))
        markScopedEdit()
    }

    public func checkpoint() throws -> BatchCheckpoint {
        try requireCurrentDictionary()
        syncQueries()
        let effective = effectiveOccurrenceSnapshot()
        var stats = BatchStats()
        stats.rows = listing.sheetStore?.sheets.reduce(0){ $0 + $1.rows.count } ?? savedRowCount ?? occurrenceTotal
        stats.positions = occurrenceTotal
        stats.positions += submitted.values.filter { $0.rawTerm.isEmpty }.count
        for row in submitted.values where row.rawTerm.isEmpty {
            switch unlinked[row.id]?.kind {
            case .confirmed: stats.confirmed += 1
            case .changed: stats.modified += 1
            case .query: break
            case nil: stats.pending += 1
            }
        }
        stats.uniqueTerms = listing.terms.count
        stats.queries = queries.values.filter { $0.status != .resolved }.count
        for item in effective {
            if item.decision.isSigned {
                if item.decision.state == .modified { stats.modified += 1 } else { stats.confirmed += 1 }
            } else if item.row.status == .matched { stats.matched += 1 }
            else if item.row.sourceKind == .aiSuggestion { stats.suggestions += 1 }
            else if item.decision.state == .pending { stats.pending += 1 }
        }
        return try BatchCheckpoint(batchID:batchID,editRevision:editRevision,dictionary:dictionary,
            draft:encodeDraftPack(),mode:mode,stats:stats,groups:groups,submitted:reviewRows,
            unlinked:unlinked,queries:Array(queries.values))
    }
}
