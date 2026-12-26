import Foundation

public struct DraftMismatch: Sendable {
    public let pack: DraftPack
    public let currentVersion: String
    public let currentSignature: String
    public var decisionsPreview: [CodingDecision] { pack.decisions }
}
public enum DraftDecodeResult: Sendable {
    case ready(DraftPack), versionMismatch(DraftMismatch), signatureMismatch(DraftMismatch)
}
public struct DraftPack: Codable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: Date
    public let dictionaryVersion: String
    public let sourceSignature: String
    public let sourceFilename: String
    public let columnOverrides: [ColumnOverride]
    public let selectedMetaColumns: [ColumnReference]
    public let terms: [ListingTerm]
    public let decisions: [CodingDecision]
    public internal(set) var fingerprint: String?
    public internal(set) var overrides: [ScopedDecision]?
    public var dictionary: DictionaryIdentity { DictionaryIdentity(version: dictionaryVersion, sourceSignature: sourceSignature) }
    var listing: ListingExtraction { ListingExtraction(sourceFilename: sourceFilename, columnOverrides: columnOverrides, selectedMetaColumns: selectedMetaColumns, terms: terms) }
    static let maximumBytes = 64 * 1024 * 1024
    public static func encodeDraftPack(snapshot: CodingSnapshot) throws -> Data {
        let pack = DraftPack(schemaVersion: 2, exportedAt: CodingSession.now(), dictionaryVersion: snapshot.dictionary.version,
            sourceSignature: snapshot.dictionary.sourceSignature, sourceFilename: snapshot.sourceFilename,
            columnOverrides: snapshot.columnOverrides, selectedMetaColumns: snapshot.selectedMetaColumns,
            terms: snapshot.items.map(\.term), decisions: snapshot.items.map(\.decision),fingerprint:snapshot.fingerprint,overrides:snapshot.overrides)
        try pack.validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]; encoder.dateEncodingStrategy = .millisecondsSince1970
        let data = try encoder.encode(pack)
        guard data.count <= maximumBytes else { throw CodingError.invalidDraft("草稿包超过 64 MB，不能导出。") }
        return data
    }
    public static func decodeDraftPack(url:URL,currentRelease:String,currentSignature:String) async throws -> DraftDecodeResult {
        let task=Task.detached(priority:.userInitiated) {
            let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max
            guard size <= maximumBytes else { throw CodingError.invalidDraft("草稿包超过 64 MB，不能读取。") }
            try Task.checkCancellation()
            return try readStream(Data(contentsOf:url,options:.mappedIfSafe),currentRelease:currentRelease,currentSignature:currentSignature)
        }
        return try await withTaskCancellationHandler(operation:{try await task.value},onCancel:{task.cancel()})
    }
    public static func decodeDraftPack(_ data: Data, currentRelease: String, currentSignature: String) throws -> DraftDecodeResult {
        guard data.count <= maximumBytes else { throw CodingError.invalidDraft("草稿包超过 64 MB，不能读取。") }
        var pack: DraftPack
        do {
            try validateJSONShape(data)
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .millisecondsSince1970
            pack = try decoder.decode(DraftPack.self, from: data)
            try pack.validate()
            pack = try pack.separatingProcedureDomains()
        } catch let error as CodingError { throw error }
        catch { throw CodingError.invalidDraft("草稿不完整或格式有误，请重新选择。") }
        let mismatch = DraftMismatch(pack: pack, currentVersion: currentRelease, currentSignature: currentSignature)
        if pack.dictionaryVersion != currentRelease { return .versionMismatch(mismatch) }
        if pack.sourceSignature != currentSignature { return .signatureMismatch(mismatch) }
        return .ready(pack)
    }
    static func validReference(_ ref: ColumnReference) -> Bool {
        !ref.sheetName.isEmpty && ref.sheetName.utf8.count <= 1024 && !ref.sheetName.contains("\0") && (0..<16_384).contains(ref.columnIndex)
    }
    static func validateListing(_ listing: ListingExtraction) throws {
        guard listing.terms.count <= 20_000, listing.occurrenceCount <= 100_000,
              !listing.sourceFilename.isEmpty, listing.sourceFilename.utf8.count <= 1024,
              !listing.sourceFilename.contains("/"), !listing.sourceFilename.contains("\\"), !listing.sourceFilename.contains("\0"),
              Set(listing.columnOverrides.map(\.reference)).count == listing.columnOverrides.count,
              Set(listing.selectedMetaColumns).count == listing.selectedMetaColumns.count,
              (listing.columnOverrides.map(\.reference) + listing.selectedMetaColumns).allSatisfy(validReference) else { throw CodingError.invalidDraft("草稿来源、列配置或术语数量无效。") }
        try listing.validateColumnRoles()
        let targets = Dictionary(uniqueKeysWithValues: listing.columnOverrides.map { ($0.reference, $0.codingType) })
        let selected = Dictionary(grouping:listing.selectedMetaColumns,by: \.sheetName).mapValues { Set($0) }
        var names = [ColumnReference:String]()
        struct Position: Hashable { let column: ColumnReference; let row: Int }
        var ids = Set<String>(), positions = Set<Position>(), sheets = Set<String>()
        for term in listing.terms {
            guard term.rawTerm.utf8.count <= 1_048_576, !term.rawTerm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  term.id == ListingTerm.key(term.rawTerm, term.codingType), ids.insert(term.id).inserted,
                  !term.occurrences.isEmpty else { throw CodingError.invalidDraft("草稿术语标识、原话或出现位置无效。") }
            for occurrence in term.occurrences {
                let reference = ColumnReference(sheetName: occurrence.sheet, columnIndex: occurrence.column)
                sheets.insert(occurrence.sheet)
                guard validReference(reference), (1...200_000).contains(occurrence.row),
                      occurrence.sourceDomain == nil || occurrence.sourceDomain == term.codingType.rawValue || (term.codingType == .procedure && ["SH","PR"].contains(occurrence.sourceDomain ?? "")),
                      targets[reference] == term.codingType, positions.insert(Position(column: reference, row: occurrence.row)).inserted,
                      occurrence.metadata.count == (selected[occurrence.sheet]?.count ?? 0),
                      Set(occurrence.metadata.map(\.column)).count == occurrence.metadata.count else { throw CodingError.invalidDraft("草稿行号、编码列或出现位置重复/不一致。") }
                for metadata in occurrence.metadata {
                    guard selected[occurrence.sheet]?.contains(metadata.column) == true,
                          names[metadata.column] == nil || names[metadata.column] == metadata.name,
                          !metadata.name.isEmpty, metadata.name.utf8.count <= 1024,
                          !ListingParser.isSensitiveHeader(metadata.name),
                          !metadata.name.components(separatedBy:" / ").contains(where:ListingParser.isSensitiveHeader),
                          metadata.value.utf8.count <= 1_048_576 else {
                        throw CodingError.invalidDraft("草稿包含未勾选、跨工作表或含个人信息的字段。")
                    }
                    names[metadata.column] = metadata.name
                }
            }
        }
        guard sheets.count <= 256 else { throw CodingError.invalidDraft("草稿超过 256 个工作表。") }
    }
    func validate() throws {
        guard (schemaVersion == 1 && overrides == nil && fingerprint == nil) ||
              (schemaVersion == 2 && overrides != nil) else { throw CodingError.invalidDraft("草稿版本或行决定字段不兼容。") }
        if let fingerprint, fingerprint.range(of:"^[0-9a-f]{64}$",options:.regularExpression) == nil { throw CodingError.invalidDraft("原文件指纹无效。") }
        guard dictionaryVersion.range(of: "^[0-9]{1,3}\\.[0-9]{1,2}$", options: .regularExpression) != nil,
              sourceSignature.range(of: "^[0-9a-fA-F]{64}$", options: .regularExpression) != nil,
              exportedAt.timeIntervalSince1970.isFinite else { throw CodingError.invalidDraft("草稿词典信息或保存时间无效。") }
        try Self.validateListing(listing)
        let ids = Set(terms.map(\.id))
        guard decisions.count == terms.count, Set(decisions.map(\.termID)) == ids else { throw CodingError.invalidDraft("草稿审阅决定缺失、重复或引用了未知术语。") }
        if let overrides, !overrides.isEmpty {
            let positions = Dictionary(uniqueKeysWithValues:terms.flatMap { t in t.occurrences.map { (OccurrenceKey($0),t.id) } })
            guard Set(overrides.map(\.key)).count == overrides.count,
                  overrides.allSatisfy({ row in
                      positions[row.key] == row.decision.termID &&
                        (row.inherited == nil || (row.isException && row.inherited?.termID == row.decision.termID))
                  }) else { throw CodingError.invalidDraft("行决定位置无效。") }
        }
        for decision in decisions + (overrides ?? []).map(\.decision) + (overrides ?? []).compactMap(\.inherited) {
            if let source = decision.baselineSourceName {
                guard !source.isEmpty, source.utf8.count <= 1024, !source.contains("/"), !source.contains("\\"),
                      decision.state == .accepted || decision.state == .modified, decision.note.hasPrefix("沿用上轮签核") else {
                    throw CodingError.invalidDraft("沿用上轮签核的来源或审阅决定无效。")
                }
            }
            if let version = decision.baselineDictionaryVersion {
                guard decision.inheritedFromBaseline, version.range(of: #"^[0-9]{1,3}\.[0-9]{1,2}$"#, options: .regularExpression) != nil else {
                    throw CodingError.invalidDraft("上轮词典版本无效。")
                }
            }
            guard decision.note.utf8.count <= 1_048_576, decision.updatedAt.timeIntervalSince1970.isFinite else { throw CodingError.invalidDraft("草稿备注或审阅时间无效。") }
            if decision.state == .accepted || decision.state == .modified {
                guard decision.lltCode != nil, decision.ptCode != nil, decision.primarySOCCode != nil else { throw CodingError.invalidDraft("已编码决定缺少 LLT/PT/主 SOC。") }
            } else if decision.lltCode != nil || decision.ptCode != nil || decision.primarySOCCode != nil { throw CodingError.invalidDraft("非正式编码状态不能包含 LLT/PT/主 SOC。") }
        }
    }
    static func validateJSONShape(_ data: Data) throws {
        func object(_ value: Any, allowed: Set<String>, required: Set<String>? = nil) throws -> [String: Any] {
            guard let dict = value as? [String: Any], Set(dict.keys).isSubset(of: allowed), (required ?? allowed).isSubset(of: Set(dict.keys)) else { throw CodingError.invalidDraft("草稿文件格式不正确，含未知字段或缺少必填字段。") }; return dict
        }
        func array(_ value: Any?) throws -> [Any] { guard let values = value as? [Any] else { throw CodingError.invalidDraft("草稿记录格式有误。") }; return values }
        let required:Set<String> = ["schemaVersion", "exportedAt", "dictionaryVersion", "sourceSignature", "sourceFilename", "columnOverrides", "selectedMetaColumns", "terms", "decisions"]
        let top = try object(JSONSerialization.jsonObject(with:data),allowed:required.union(["fingerprint","overrides"]),required:required)
        var records = try array(top["decisions"])
        if let entries = top["overrides"] {
            for entry in try array(entries) {
                let item = try object(entry,allowed:["key","decision","isException","inherited"],required:["key","decision","isException"])
                if let inherited = item["inherited"] { records.append(inherited) }
                _ = try object(item["key"] as Any,allowed:["sheet","row","column"])
                records.append(item["decision"] as Any)
            }
        }
        for value in try array(top["columnOverrides"]) { _ = try object(value, allowed: ["sheetName", "columnIndex", "codingType"]) }
        for value in try array(top["selectedMetaColumns"]) { _ = try object(value, allowed: ["sheetName", "columnIndex"]) }
        for value in try array(top["terms"]) {
            let term = try object(value, allowed: ["id", "rawTerm", "codingType", "occurrences"])
            for value in try array(term["occurrences"]) {
                let occurrence = try object(value, allowed: ["sheet", "column", "row", "metadata", "sourceDomain"], required: ["sheet", "column", "row", "metadata"])
                for value in try array(occurrence["metadata"]) {
                    let meta = try object(value, allowed: ["column", "name", "value"])
                    _ = try object(meta["column"] as Any, allowed: ["sheetName", "columnIndex"])
                }
            }
        }
        for value in records {
            _ = try object(value, allowed: ["termID", "state", "lltCode", "ptCode", "primarySOCCode", "note", "updatedAt", "baselineSourceName", "baselineDictionaryVersion"], required: ["termID", "state", "note", "updatedAt"])
        }
    }
}

extension DictionaryIdentity {
    init(version: String, sourceSignature: String) { self.version = version; self.sourceSignature = sourceSignature }
}

extension DraftPack {
    /// v1 PROCEDURE was shared by SH and PR. Validate old IDs before changing them.
    func separatingProcedureDomains() throws -> Self {
        guard schemaVersion == 1, terms.contains(where:{ $0.codingType == .procedure }) else { return self }
        var mapping = [ColumnReference:CodingType]()
        for term in terms where term.codingType == .procedure {
            for o in term.occurrences {
                let ref = ColumnReference(sheetName:o.sheet,columnIndex:o.column)
                let domain = o.sourceDomain.flatMap(CodingType.init(rawValue:)) ?? .procedure
                if let previous = mapping[ref], previous != domain { throw CodingError.invalidDraft("同一列对应多种编码类型") }
                mapping[ref] = domain
            }
        }
        let columns = columnOverrides.map { c in
            ColumnOverride(sheetName:c.sheetName,columnIndex:c.columnIndex,codingType:mapping[c.reference] ?? c.codingType)
        }
        let decisionsByID = Dictionary(uniqueKeysWithValues:decisions.map { ($0.termID,$0) })
        var rows = [ListingTerm](), updated = [CodingDecision]()
        for term in terms {
            let original = decisionsByID[term.id]!
            let groups = Dictionary(grouping:term.occurrences) { o in
                mapping[ColumnReference(sheetName:o.sheet,columnIndex:o.column)] ?? term.codingType
            }
            for domain in groups.keys.sorted(by:{ $0.rawValue < $1.rawValue }) {
                let id = ListingTerm.key(term.rawTerm,domain)
                rows.append(ListingTerm(id:id,rawTerm:term.rawTerm,codingType:domain,occurrences:groups[domain]!))
                if groups.count == 1 {
                    updated.append(CodingDecision(termID:id,state:original.state,lltCode:original.lltCode,ptCode:original.ptCode,
                        primarySOCCode:original.primarySOCCode,note:original.note,updatedAt:original.updatedAt,
                        baselineSourceName:original.baselineSourceName,baselineDictionaryVersion:original.baselineDictionaryVersion))
                } else {
                    let prior = original.lltCode.map { String($0) } ?? original.state.rawValue
                    updated.append(CodingDecision(termID:id,state:.pending,lltCode:nil,ptCode:nil,primarySOCCode:nil,
                        note:"旧档混域｜\(prior)｜\(original.note)",updatedAt:original.updatedAt))
                }
            }
        }
        let pack = Self(schemaVersion:schemaVersion,exportedAt:exportedAt,dictionaryVersion:dictionaryVersion,
                        sourceSignature:sourceSignature,sourceFilename:sourceFilename,columnOverrides:columns,
                        selectedMetaColumns:selectedMetaColumns,terms:rows,decisions:updated)
        try pack.validate()
        return pack
    }
}
