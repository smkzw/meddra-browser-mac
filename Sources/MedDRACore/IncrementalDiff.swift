import Foundation

public enum CodingDiffCategory: String, CaseIterable, Sendable {
    case unchangedInherited, added, modifiedVerbatim, dictionaryConflict
}
public enum DiffMatchMode: String, Sendable { case recordMatched, termMatched }
public enum DictionaryConflictReason: String, Sendable { case missingLLT, nonCurrentLLT, parentPTChanged }
public enum DiffFilter: String, CaseIterable, Sendable {
    case all, changesOnly, added, modifiedVerbatim, dictionaryConflict, unchangedInherited

    public func matches(_ diff: CodingDiff?, decision: CodingDecision) -> Bool {
        switch self {
        case .all: return true
        case .changesOnly:
            guard decision.inheritedFromBaseline else { return true }
            guard let diff else { return false }
            return diff.category != .unchangedInherited || decision.lltCode != diff.previousLLTCode
        default: return diff?.category.rawValue == rawValue
        }
    }
}

public struct CodingDiff: Sendable {
    public let category: CodingDiffCategory
    public let matchMode: DiffMatchMode
    public let previousVerbatim: String?
    public let previousLLTCode, previousPTCode, currentPTCode: UInt32?
    public var priorLLTCode: UInt32? { previousLLTCode }
    public let changedFields: [String]
    public let conflictReason: DictionaryConflictReason?
    public let inheritedOccurrenceCount, addedOccurrenceCount: Int
    public let previousState: ReviewState?
    public let previousNote: String?
}

public struct CodingDiffSummary: Sendable {
    public let baselineSourceName: String
    public let baselineDictionaryVersion: String?
    public let total, unchangedInherited, eligible, inherited, added, modifiedVerbatim, dictionaryConflict: Int
    public var skippedFraction: Double { total == 0 ? 0 : Double(inherited) / Double(total) }
}

private struct PriorRecord: Sendable {
    let raw: String
    let type: CodingType?
    let sheet: String
    let projection: ClinicalProjection
    var fields: [String:String] { projection.fields }
    let completeMetadata: Bool
    let ambiguousEscape: Bool
    let llt: UInt32
    let pt: UInt32?
    let state: ReviewState
    let note: String
}

public struct CodingBaseline: Sendable {
    public let sourceName: String
    public let dictionaryVersion: String?
    private let records: [PriorRecord]

    public static func load(from url: URL) throws -> Self { try load(from:url,projectLabel:nil) }
    static func load(from url: URL, projectLabel: String?) throws -> Self {
        let name = projectLabel ?? url.lastPathComponent
        guard !name.isEmpty, name.utf8.count <= 1024, !name.contains("\\") else {
            throw ListingError.invalidFile("上轮清单文件名无效。")
        }
        let isJSON = url.pathExtension.lowercased() == "json"
        let maxSize = isJSON ? DraftPack.maximumBytes : ImportLimits().maxUncompressedBytes
        guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= maxSize else {
            throw ListingError.invalidFile("上轮清单为空或超过文件大小上限。")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maxSize else { throw ListingError.limitExceeded("上轮清单超过文件大小上限。") }
        var records = [PriorRecord]()
        var version: String?
        if isJSON {
            let pack: DraftPack
            do {
                switch try DraftPack.readStream(data, currentRelease: "", currentSignature: "") {
                case .ready(let draft): pack = draft
                case .versionMismatch(let mismatch), .signatureMismatch(let mismatch): pack = mismatch.pack
                }
            } catch is CancellationError { throw CancellationError() }
            catch { throw CodingError.invalidDraft("上轮草稿内容损坏或不符合受控草稿格式，请核对文件。") }
            version = pack.dictionaryVersion
            let decisions = Dictionary(uniqueKeysWithValues: pack.decisions.map { ($0.termID, $0) })
            let overrides = Dictionary(uniqueKeysWithValues:(pack.overrides ?? []).map { ($0.key,$0.decision) })
            for term in pack.terms {
                for o in term.occurrences {
                guard let d = overrides[OccurrenceKey(o)] ?? decisions[term.id], d.automaticSource == nil, d.state == .accepted || d.state == .modified, let code = d.lltCode else { continue }
                    var projection = o.projection(for: term.codingType)
                    if term.codingType == .procedure { projection.fields["DOMAIN"] = o.sourceDomain }
                    records.append(PriorRecord(raw: term.rawTerm, type: term.codingType, sheet: o.sheet,
                        projection: projection, completeMetadata: true, ambiguousEscape: false,
                        llt: code, pt: d.ptCode, state: d.state, note: d.note))
                }
            }
        } else {
            guard url.pathExtension.lowercased() == "csv" else { throw ListingError.invalidFile("请使用正式编码 CSV 或本应用保存的草稿。") }
            var header: BaselineHeader?
            try ListingParser.readDelimited(data, delimiter: nil, limits: ImportLimits()) { row in
                if row.cells.values.allSatisfy({ $0.isEmpty }) { return }
                guard let columns = header else { header = try BaselineHeader(row); return }
                if let record = try columns.parse(row, version: &version) { records.append(record) }
                guard records.count <= 100_000 else { throw ListingError.limitExceeded("上轮清单超过 100,000 条记录。") }
            }
        }
        guard !records.isEmpty else { throw ListingError.invalidFile("上轮清单中没有已确认的正式编码。") }
        return Self(sourceName: name, dictionaryVersion: version, records: records)
    }
}

private struct BaselineHeader {
    let width: Int
    var columns = [String:[Int]]()
    let native: Bool
    var escapeColumn: Int?
    var metadata = [(Int,String)]()

    init(_ row: ListingRow) throws {
        width = row.cells.count
        native = row.cells[0] == "词典版本" && row.cells[1] == "索引签名" && row.cells[3] == "原词"
        let aliases = ["VERBATIM":"VERBATIM", "RAWTERM":"VERBATIM", "原词":"VERBATIM",
            "LLTCODE":"LLT_CODE", "LLT代码":"LLT_CODE", "PTCODE":"PT_CODE", "PT代码":"PT_CODE",
            "SOCCODE":"SOC_CODE", "主SOC代码":"SOC_CODE", "DECISION":"DECISION", "审阅状态":"DECISION",
            "NOTE":"NOTE", "备注":"NOTE", "SOURCESHEET":"SOURCE_SHEET", "来源SHEET":"SOURCE_SHEET",
            "TERMTYPE":"TERM_TYPE", "编码类型":"TERM_TYPE", "DICTIONARYVERSION":"VERSION", "MEDDRAVERSION":"VERSION", "词典版本":"VERSION"]

        var seen = Set<String>()
        for i in 0..<width {
            let label = row.cells[i] ?? ""
            if native && label == CSVExporter.escapeHeader {
                guard escapeColumn == nil else { throw ListingError.invalidFile("上轮清单含重复的格式标识列，请重新导出。") }
                escapeColumn = i
                continue
            }
            // v2.0 stored metadata under “sheet · label [column]”. Never treat a
            // user-selected metadata column as a decision, a note or a code.
            if native, let range = label.range(of: " · "), let end = label.range(of: " [", options: .backwards),
               range.upperBound <= end.lowerBound {
                let title = String(label[range.upperBound..<end.lowerBound])
                if !ListingParser.isSensitiveHeader(title) {
                    metadata.append((i, title))
                }
                continue
            }
            guard !ListingParser.isSensitiveHeader(label) else { continue }
            let key = ListingParser.key(label)
            guard let field = aliases[key] ?? ListingParser.clinicalColumn(label) else { continue }
            if !native && ListingParser.clinicalColumns.contains(field) {
                metadata.append((i, label))
            }
            guard seen.insert(key).inserted else { throw ListingError.invalidFile("上轮清单存在重复列，请核对 \(field)。") }
            if native || aliases[key] != nil { columns[field, default: []].append(i) }
        }
        guard columns["VERBATIM"] != nil, columns["LLT_CODE"] != nil else {
            throw ListingError.invalidFile("上轮清单须包含原话列和 LLT 编码列。")
        }
    }

    func parse(_ row: ListingRow, version: inout String?) throws -> PriorRecord? {
        func invalid(_ field: String) -> ListingError { .invalidFile("上轮清单第 \(row.number) 行 \(field) 缺失、冲突或无效。") }
        guard width == row.cells.count else { throw invalid("列数") }
        if let escapeColumn, row.cells[escapeColumn] != CSVExporter.escapeVersion { throw invalid("CSV_ESCAPE") }
        var ambiguousEscape = false
        func decoded(_ i: Int) -> String {
            let value = row.cells[i] ?? ""
            guard value.hasPrefix("'") else { return value }
            let original = String(value.dropFirst())
            guard CSVExporter.neutralized(original) == value else { return value }
            guard escapeColumn != nil else {
                ambiguousEscape = true
                return value
            }
            return original
        }
        var values = [String:String]()
        for (field, indices) in columns {
            for i in indices {
                let value = decoded(i)
                if value.isEmpty { continue }
                if let other = values[field], other != value {
                    guard native && field == "TERM_TYPE" && other == "手术" && ["SH","PR","PROCEDURE"].contains(value)
                        || native && field == "TERM_TYPE" && other == "其他" && value == "OTHER" else { throw invalid(field) }
                }
                values[field] = value
            }
        }
        let state: ReviewState
        switch values["DECISION"]?.lowercased() {
        case nil where columns["DECISION"] == nil, "accepted", "人工接受", "已匹配": state = .accepted
        case "modified", "人工改码", "已调整": state = .modified
        case "pending", "rejected", "queried", "querysplit", "待人工确认", "人工拒绝", "待质疑/复合拆分": return nil
        default: throw invalid("DECISION")
        }
        guard let raw = values["VERBATIM"], !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid("VERBATIM") }
        func code(_ key: String) throws -> UInt32? {
            guard let text = values[key] else { return nil }
            guard text.utf8.count == 8, let number = UInt32(text), String(number) == text else { throw invalid(key) }
            return number
        }
        guard let llt = try code("LLT_CODE") else { throw invalid("LLT_CODE") }
        _ = try code("SOC_CODE")
        var type: CodingType?
        if let text = values["TERM_TYPE"] {
            type = ["手术":CodingType.procedure, "其他":.other][text] ?? CodingType(rawValue: text.uppercased())
            guard type != nil else { throw invalid("TERM_TYPE") }
        }
        if let v = values["VERSION"] {
            guard v.range(of: #"^[0-9]{1,3}\.[0-9]{1,2}$"#, options: .regularExpression) != nil, version == nil || version == v else { throw invalid("词典版本") }
            version = v
        }
        let domain = values["TERM_TYPE"]?.uppercased()
        var projection = ClinicalProjection(metadata.map { ($0.1, decoded($0.0)) }, domain: domain)
        for key in ListingParser.clinicalColumns where columns[key] != nil {
            if projection.fields[key] != values[key] && (escapeColumn != nil || projection.fields[key] != nil) {
                throw invalid(key)
            }
            projection.fields[key] = values[key]
        }
        if let domain, ["SH","PR"].contains(domain) { projection.fields["DOMAIN"] = domain }
        return PriorRecord(raw: raw, type: type, sheet: values["SOURCE_SHEET"] ?? "",
                           projection: projection, completeMetadata: escapeColumn != nil, ambiguousEscape: ambiguousEscape,
                           llt: llt, pt: try code("PT_CODE"), state: state, note: values["NOTE"] ?? "")
    }
}

extension CodingBaseline {
    private struct Anchor: Hashable {
        let type: CodingType?
        let sheet, subject, event, term: String
    }

    func compare(_ listing: ListingExtraction, reader: Mdx2Reader) throws -> [String:CodingDiff] {
        let bySubject = records.contains { !($0.fields["SUBJID"] ?? "").isEmpty }
        func placeholder(_ text: String) -> Bool {
            ["", "-", "N/A", "NA", "ND", "UNK", "UNKNOWN", "NULL", "NONE", "未查", "未做", "未进行", "无结果"]
                .contains(text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
        }
        let mode: DiffMatchMode = bySubject ? .recordMatched : .termMatched
        let useType = records.contains { $0.type != nil }
        let useSheet = records.contains { !$0.sheet.isEmpty }
        let useEvent = records.contains { !($0.fields["AESPID"] ?? "").isEmpty }
        let types = Set(listing.terms.map(\.codingType))
        func normalized(_ raw: String) -> String { ClinicalLinguistics.normalize(raw, ignoreDiacritics: false) }
        func anchor(_ type: CodingType?, _ sheet: String, _ fields: [String:String], _ raw: String) -> Anchor {
            Anchor(type: useType ? type : nil, sheet: useSheet ? sheet : "",
                   subject: bySubject ? fields["SUBJID"] ?? "" : "", event: useEvent ? fields["AESPID"] ?? "" : "",
                   term: bySubject ? "" : normalized(raw))
        }
        var index = [Anchor:[Int]](), codes = [CodingType?:[String:Set<UInt32>]]()
        for (i, old) in records.enumerated() {
            let key = anchor(old.type, old.sheet, old.fields, old.raw)
            codes[old.type, default: [:]][normalized(old.raw), default: []].insert(old.llt)
            if bySubject && placeholder(key.subject) { continue }
            index[key, default: []].append(i)
        }

        // Reserve exact matches before resolving changes so a new row cannot
        // consume another occurrence's signed decision simply by sorting first.
        struct Position: Hashable { let sheet: String; let column, row: Int }
        func position(_ o: ListingOccurrence) -> Position { Position(sheet: o.sheet, column: o.column, row: o.row) }
        var matches = [Position:Int](), ambiguous = Set<Position>()
        do {
            typealias Current = (position: Position, raw: String, fields: [String:String])
            var groups = [Anchor:[Current]]()
            for term in listing.terms {
                for o in term.occurrences {
                    let fields = o.projection(for: term.codingType).fields
                    let key = anchor(term.codingType, o.sheet, fields, term.rawTerm)
                    if index[key] != nil { groups[key, default: []].append((position(o), term.rawTerm, fields)) }
                }
            }
            for (key, group) in groups {
                try Task.checkCancellation()
                let previous = index[key]!
                var remaining = Set(previous), unmatched = group
                // Resolve repeated events by date and verbatim before pairing any remaining positions.
                if (!bySubject || key.event.isEmpty) && (previous.count > 1 || group.count > 1) {
                    for fields in [["START_DATE","VERBATIM"], ["START_DATE"], ["VERBATIM"]] {
                        func token(_ raw: String, _ meta: [String:String]) -> [String] {
                            fields.map { $0 == "VERBATIM" ? raw : meta[$0] ?? "" }
                        }
                        let buckets = Dictionary(grouping: remaining) { token(records[$0].raw, records[$0].fields) }
                        let current = Dictionary(grouping: unmatched) { token($0.raw, $0.fields) }
                        for (k, rows) in current where rows.count == 1 && !k.contains("") {
                            guard let ids = buckets[k], ids.count == 1, let id = ids.first else { continue }
                            matches[rows[0].position] = id
                            remaining.remove(id)
                        }
                        unmatched.removeAll { matches[$0.position] != nil }
                        if unmatched.isEmpty || remaining.isEmpty { break }
                    }
                }
                if let id = remaining.min() {
                    // Each signed position can cover at most one current row.
                    // Indistinguishable term-only copies are safe only if the
                    // source data and decision agree across the entire bucket.
                    let first = records[id]
                    let equivalent = remaining.allSatisfy {
                        let old = records[$0]
                        return old.raw == first.raw && old.fields == first.fields &&
                            old.projection.sources == first.projection.sources &&
                            old.state == first.state && old.note == first.note &&
                            old.pt == first.pt && old.llt == first.llt && !old.ambiguousEscape
                    }
                    let tied = remaining.count > 1 || unmatched.count > 1
                    let identicalExcess = key.event.isEmpty && unmatched.count > remaining.count &&
                        unmatched.allSatisfy { $0.raw == first.raw && $0.fields == unmatched.first?.fields }
                    for (row, old) in zip(unmatched, remaining.sorted()) {
                        matches[row.position] = old
                        if tied && !(equivalent && (!bySubject || identicalExcess)) {
                            ambiguous.insert(row.position)
                        }
                    }
                }
            }
        }

        var results = [String:CodingDiff]()
        for term in listing.terms {
            try Task.checkCancellation()
            let name = normalized(term.rawTerm)
            let priorCodes = codes[useType ? term.codingType : nil]?[name] ?? []
            var changes = Set<String>(), added = 0, eligible = 0
            var reference: PriorRecord?, conflict: DictionaryConflictReason?
            let compound = CodingSession.hasCompound(term, reader: reader)
            let nonCurrent = CodingSession.nonCurrentSource(term.rawTerm, reader: reader) != nil
            for o in term.occurrences {
                let p = position(o)
                guard let i = matches[p] else { added += 1; continue }
                let old = records[i], projection = o.projection(for: term.codingType)
                let fields = projection.fields
                let llt = reader.term(code: old.llt, level: .llt)
                var changed = Set<String>()
                var reason: DictionaryConflictReason?
                if let llt {
                    if !llt.current { reason = .nonCurrentLLT }
                    else if let pt = old.pt, pt != llt.parentPT { reason = .parentPTChanged }
                    else if old.pt == nil && dictionaryVersion != nil && dictionaryVersion != reader.dictionaryVersion {
                        changed.insert("PT_CODE")
                    }
                } else { reason = .missingLLT }
                if placeholder(term.rawTerm) { changed.insert("VERBATIM") }
                let event = old.fields["AESPID"] ?? ""
                if ambiguous.contains(p) || old.ambiguousEscape || (!event.isEmpty && placeholder(event)) { changed.insert("RECORD_ANCHOR") }
                if let domain = old.fields["DOMAIN"], domain != (o.sourceDomain ?? term.codingType.rawValue) { changed.insert("TERM_TYPE") }
                if !useType && types.count > 1 { changed.insert("TERM_TYPE") }
                if priorCodes.count > 1 { changed.insert("LLT_CODE") }
                if bySubject && !old.raw.utf8.elementsEqual(term.rawTerm.utf8) { changed.insert("VERBATIM") }
                for key in ListingParser.clinicalColumns.dropFirst(2) where (old.fields[key] ?? "") != (fields[key] ?? "") {
                    changed.insert(key)
                }
                changed.formUnion(projection.changes(from: old.projection, termOnly: !bySubject, complete: old.completeMetadata))
                if compound && (old.state != .modified || placeholder(substantiveRationale(from: old.note))) {
                    changed.insert("NOTE")
                }
                if old.state == .accepted && nonCurrent {
                    changed.insert("VERBATIM")
                }
                if let first = reference, first.state != old.state || first.note != old.note { changed.insert("DECISION") }
                if reference == nil || (reason != nil && conflict == nil) || (conflict == nil && changes.isEmpty && !changed.isEmpty) {
                    reference = old
                }
                conflict = conflict ?? reason
                changes.formUnion(changed)
                if reason == nil && changed.isEmpty { eligible += 1 }
            }
            let category: CodingDiffCategory
            if conflict != nil { category = .dictionaryConflict }
            else if !bySubject && added > 0 { category = .added }
            else if !changes.isEmpty { category = .modifiedVerbatim }
            else if added > 0 { category = .added }
            else { category = .unchangedInherited }
            let currentPT = reference.flatMap { reader.term(code: $0.llt, level: .llt)?.parentPT }
            results[term.id] = CodingDiff(category: category, matchMode: mode, previousVerbatim: reference?.raw,
                previousLLTCode: reference?.llt, previousPTCode: reference?.pt, currentPTCode: currentPT,
                changedFields: changes.sorted(), conflictReason: conflict, inheritedOccurrenceCount: eligible,
                addedOccurrenceCount: added, previousState: reference?.state, previousNote: reference?.note)
        }
        return results
    }
}
