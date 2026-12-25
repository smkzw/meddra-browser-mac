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
    public internal(set) var baselineSourceName: String?
    public internal(set) var baselineDictionaryVersion: String?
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
}
public struct SuggestionProgress: Sendable { public let completed: Int; public let total: Int }
public struct AcceptanceSkip: Sendable { public let termID: String; public let reasonZh: String }
public struct BatchAcceptanceResult: Sendable { public let acceptedCount: Int; public let skipped: [AcceptanceSkip] }

public actor CodingSession {
    public let dictionary: DictionaryIdentity
    private let listing: ListingExtraction
    private let occurrenceTotal: Int
    private var reader: Mdx2Reader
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
    public init(listing: ListingExtraction, reader: Mdx2Reader) throws {
        try DraftPack.validateListing(listing)
        self.listing = listing; self.occurrenceTotal = listing.occurrenceCount; self.reader = reader; dictionary = DictionaryIdentity(reader: reader)
        termsByID = Dictionary(uniqueKeysWithValues: listing.terms.map { ($0.id, $0) })
        stateCounts = [.pending:listing.terms.count]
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
        listing = extraction; self.occurrenceTotal = extraction.occurrenceCount; self.reader = reader; dictionary = DictionaryIdentity(reader: reader)
        termsByID = Dictionary(uniqueKeysWithValues: extraction.terms.map { ($0.id, $0) })
        decisions = Dictionary(uniqueKeysWithValues: draft.decisions.map { ($0.termID, $0) })
        for decision in draft.decisions { stateCounts[decision.state,default:0] += 1 }
    }
    /// Marks only the captured revision saved; later edits remain dirty.
    public func markSaved(revision:UInt64) { if revision <= editRevision { savedRevision = max(savedRevision,revision) } }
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
    public func updateActiveDictionary(_ reader: Mdx2Reader) { self.reader = reader; generation += 1 }
    public var status: CodingSessionStatus { Self.lockReason(bound: dictionary, current: DictionaryIdentity(reader: reader)).map(CodingSessionStatus.versionLocked) ?? .ready }
    private func requireCurrentDictionary() throws {
        if let reason = Self.lockReason(bound: dictionary, current: DictionaryIdentity(reader: reader)) { throw CodingError.versionLocked(reason) }
    }
    public var summary: CodingSummary {
        CodingSummary(totalTerms:listing.terms.count,occurrenceCount:occurrenceTotal,
            pending:stateCounts[.pending,default:0],accepted:stateCounts[.accepted,default:0],modified:stateCounts[.modified,default:0],rejected:stateCounts[.rejected,default:0],querySplit:stateCounts[.querySplit,default:0],eligibleExact:status == .ready ? exactCount:0,withWarnings:warningCount)
    }
    private func eligible(_ id:String) -> Bool { decisions[id]?.state == .pending && suggestions[id]?.compoundAlert == nil && suggestions[id]?.hits.contains(where: \.isEligibleForExactBatchAccept) == true }
    private func warned(_ id:String) -> Bool { suggestions[id]?.compoundAlert != nil || suggestions[id]?.hits.contains(where:{$0.clinicalWarning != nil}) == true }
    private func setDecision(_ decision:CodingDecision) {
        let id = decision.termID, oldEligible = eligible(id)
        stateCounts[decisions[id]!.state,default:0] -= 1
        decisions[id] = decision; stateCounts[decision.state,default:0] += 1
        exactCount += (eligible(id) ? 1:0) - (oldEligible ? 1:0)
        editRevision += 1; pageCache.removeAll()
    }
    public func snapshot() -> CodingSnapshot {
        let items = listing.terms.map { CodingItem(term: $0, suggestion: suggestions[$0.id], decision: decisions[$0.id]!, diff: diffs[$0.id]) }
        return CodingSnapshot(sourceFilename: listing.sourceFilename, dictionary: dictionary, status: status,
                              columnOverrides: listing.columnOverrides, selectedMetaColumns: listing.selectedMetaColumns, items: items, summary: summary, diffSummary: diffSummary)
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
                for term in chunk {
                    try Task.checkCancellation()
                    let query = term.rawTerm
                    var response = engine.search(query, options: options)
                    if let old = Self.nonCurrentSource(query,reader:engine.reader) {
                        let warning = ClinicalWarning(type:.nonCurrentLLT,messageZh:"原词对应非当前 LLT，不能直接接受，请核实后人工改码。")
                        let hit = SearchHit(term:old,score:99,matchChannel:.c0,matchLabelZh:"非当前 LLT",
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
                suggestions[id] = response
                exactCount += (eligible(id) ? 1:0) - (oldExact ? 1:0)
                warningCount += (warned(id) ? 1:0) - (oldWarning ? 1:0)
            }
            pageCache.removeAll()
            progress(SuggestionProgress(completed: min(total, offset + size), total: total))
        }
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
            if decision.state == .accepted && nonCurrentSource(term.rawTerm,reader:reader) != nil {
                throw CodingError.invalidDecision("原词为非当前 LLT，不能直接接受，请核实后人工改码。")
            }
            if hasCompound(term, reader: reader) {
                guard decision.state == .modified, !substantiveRationale(from: decision.note).isEmpty else { throw CodingError.invalidDecision("复合事件不能直接接受；请标记待质疑/拆分，或人工改码并填写依据。") }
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
        setDecision(decision)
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
    public func exportCodedCSV() throws -> Data {
        try requireCurrentDictionary(); return try CSVExporter.coded(snapshot: snapshot(), reader: reader)
    }
    public func exportExceptionsCSV() throws -> Data {
        try requireCurrentDictionary()
        // Generate missing compound references without modifying review state.
        return try CSVExporter.exceptions(snapshot: snapshot(), reader: reader)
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
    public let directory:URL
    public let revision:UInt64
    public var codedCSV:URL { directory.appendingPathComponent("coded.csv") }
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
        var staged=[CodingDecision]()
        for id in termIDs {
            guard let term=termsByID[id] else { throw CodingError.invalidTerm }
            var llt:UInt32?,pt:UInt32?,soc:UInt32?
            if input.state == .modified {
                let codes=try Self.validatedCodes(llt:input.lltCode,pt:input.ptCode,reader:reader)
                llt=codes.0.code;pt=codes.1.code;soc=codes.2.code
            } else if input.lltCode != nil || input.ptCode != nil { throw CodingError.invalidDecision("该状态不能携带编码") }
            let d=CodingDecision(termID:id,state:input.state,lltCode:llt,ptCode:pt,primarySOCCode:soc,note:input.note,updatedAt:Self.now())
            try Self.validateDecision(d,term:term,reader:reader);staged.append(d)
        }
        for decision in staged { setDecision(decision) }
    }
    /// Creates a new bundle directory atomically; an existing destination is never overwritten.
    public func exportBundle(to destination:URL) async throws -> CodingExportBundle {
        try requireCurrentDictionary()
        let frozen=snapshot(), revision=editRevision, reader=self.reader
        let task=Task.detached(priority:.userInitiated) {
            let fm=FileManager.default, temp=destination.deletingLastPathComponent().appendingPathComponent(".export-"+UUID().uuidString)
            try fm.createDirectory(at:temp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
            defer { try? fm.removeItem(at:temp) }
            let coded = try CSVExporter.write(snapshot:frozen,reader:reader,url:temp.appendingPathComponent("coded.csv"),exceptions:false)
            let exceptions = try CSVExporter.write(snapshot:frozen,reader:reader,url:temp.appendingPathComponent("exceptions.csv"),exceptions:true)
            let manifest:[String:Any] = ["revision":revision,"terms":frozen.summary.totalTerms,"occurrences":frozen.summary.occurrenceCount,"dictionaryVersion":frozen.dictionary.version,
                "sourceSignature":frozen.dictionary.sourceSignature,"codedRowCount":coded.rows,"exceptionRowCount":exceptions.rows,
                "codedCSVSHA256":coded.sha256,"exceptionsCSVSHA256":exceptions.sha256]
            try JSONSerialization.data(withJSONObject:manifest,options:.sortedKeys).write(to:temp.appendingPathComponent("manifest.json"))
            try Task.checkCancellation();try fm.moveItem(at:temp,to:destination)
            return CodingExportBundle(directory:destination,revision:revision)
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
        baselineName = baseline.sourceName
        baselineVersion = baseline.dictionaryVersion
        pageCache.removeAll()
        return diffSummary!
    }

    public func clearBaselineComparison() {
        baselineName = nil
        baselineVersion = nil
        diffs.removeAll()
        pageCache.removeAll()
    }

    /// nil selects all eligible pending rows. An explicit selection is atomic:
    /// even one ineligible ID invalidates the entire operation.
    @discardableResult
    public func applyInheritedDecisions(termIDs: [String]? = nil) throws -> Int {
        try requireCurrentDictionary()
        guard let name = baselineName else { throw CodingError.invalidDecision("请先比对上轮签核基线。") }
        let ids = termIDs ?? listing.terms.compactMap {
            diffs[$0.id]?.category == .unchangedInherited && decisions[$0.id]?.state == .pending ? $0.id : nil
        }
        guard Set(ids).count == ids.count else { throw CodingError.invalidTerm }
        var staged = [CodingDecision]()
        for id in ids {
            try Task.checkCancellation()
            guard let diff = diffs[id], let term = termsByID[id], diff.category == .unchangedInherited,
                  decisions[id]?.state == .pending, let state = diff.previousState, state == .accepted || state == .modified,
                  diff.inheritedOccurrenceCount == term.occurrences.count else {
                throw CodingError.invalidDecision("只能沿用未变更且待审的上轮签核记录。")
            }
            let (llt, pt, soc) = try Self.validatedCodes(llt: diff.previousLLTCode, pt: diff.previousPTCode, reader: reader)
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
