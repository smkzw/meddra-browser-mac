import Foundation

public enum CodingRisk: String, Codable, Sendable, CaseIterable {
    case p0 = "P0"
    case p1 = "P1"
    case p2 = "P2"
    case ok = "OK"
}

struct AuditField {
    let prefix: String
    let level: TermLevel
    let code: Bool
    let reported: Bool

    func matches(_ group: String, domain: CodingType, groups: [String]) -> Bool {
        if groups.count == 1 { return prefix.isEmpty || prefix == group || prefix == domain.rawValue }
        return prefix == group && groups.filter { $0 == group }.count == 1
    }

    static func parse(_ header: String) -> Self? {
        var key = ListingParser.key(ListingParser.extractOID(header) ?? header)
        var prefix = ""
        if let d = ListingParser.domains.first(where: key.hasPrefix) {
            key.removeFirst(d.count)
            let number = key.prefix(while: \.isNumber)
            prefix = d + number
            key.removeFirst(number.count)
        }
        // The coding stem can include the source OID (e.g. MH1TERM_LLT_CD).
        if !prefix.isEmpty, let stem = ["TERM","TRT"].first(where:key.hasPrefix) {
            key.removeFirst(stem.count)
            let number = key.prefix(while: \.isNumber)
            prefix += number
            key.removeFirst(number.count)
        }
        let suffix = key.reversed().prefix(while: \.isNumber)
        key.removeLast(suffix.count)
        prefix += String(suffix.reversed())
        let code = ["CODE", "CD", "代码", "编码"].contains(where: key.hasSuffix)
        for ending in ["CODE", "CD", "代码", "编码", "中文", "英文", "ZH", "EN", "TERM", "NAME", "名称"] where key.hasSuffix(ending) {
            key.removeLast(ending.count)
        }
        let levels: [String: TermLevel] = [
            "LLT": .llt, "低位语": .llt, "PT": .pt, "首选术语": .pt, "DECOD": .pt,
            "SOC": .soc, "主SOC": .soc, "系统器官分类": .soc, "BODSYS": .soc,
        ]
        guard let level = levels[key] else { return nil }
        return Self(prefix: prefix, level: level, code: code, reported: key == "BODSYS")
    }
}

public struct ReviewRowID: Codable, Hashable, Sendable {
    public let batch: UUID, sheet: String, row: Int, group: String, column: Int
    public var key: OccurrenceKey { .init(sheet:sheet,column:column,row:row) }
}

public struct AuditFinding: Codable, Sendable, Equatable {
    public let risk: CodingRisk, reason: String
}

public struct AuditRow: Codable, Identifiable, Sendable {
    public let id: ReviewRowID, domain: CodingType, rawTerm: String
    public let submittedLLT: UInt32?, submittedPT: UInt32?
    public let original: [String: String], submittedFields: [String:String], findings: [AuditFinding]
    public let candidates: [MedDRATerm], pt: MedDRATerm?, soc: MedDRATerm?
    let context: [String: String]
    public var risk: CodingRisk { CodingRisk.allCases.first { r in findings.contains { $0.risk == r } } ?? .ok }
    public var llt: MedDRATerm? { candidates.count == 1 ? candidates.first : nil }
}

public struct ConsistencyGroup: Sendable {
    public enum Kind: Sendable { case differentCodes, differentTerms }
    public let domain: CodingType, kind: Kind, ids: [ReviewRowID]
}

public struct AuditResolution: Codable, Sendable, Equatable {
    public enum Kind:String,Codable,Sendable { case confirmed = "已确认原码", changed = "已调整", query = "待质疑" }
    public let lltCode: UInt32?, kind:Kind, note: String
    var singleRow: Bool? = nil
    public var query:Bool { kind == .query }
}

enum AuditCheck {
    static func parse(document: ListingDocument, reader: Mdx2Reader, sheets: Set<String>?, batch:UUID) throws -> ([AuditRow],ListingExtraction) {
        let names = sheets ?? document.defaultAuditSelection()
        let verified = try ListingParser.prepareSelection(document, sheetNames: names)
        let selected = verified.summaries.filter { names.contains($0.name) }
        let projection = Dictionary(
            uniqueKeysWithValues: selected.map { sheet in
                (
                    sheet.name,
                    Set(
                        sheet.columns.filter {
                            !$0.isSensitive
                                && ($0.suggestedMetadata || $0.suggestedCodingType != nil
                                    || AuditField.parse($0.oid ?? $0.name) != nil || $0.name == "VERBATIM"
                                    || $0.name == "TERM_TYPE")
                        }.map(\.index))
                )
            })
        let source =
            try document.workbookData.map {
                try XLSXParser.read($0, limits: document.limits, projection: projection, codingColumns: projection)
            } ?? document.sheets
        let engine = SearchEngine(reader: reader)
        var result = [AuditRow]()
        for sheet in source where names.contains(sheet.summary.name) {
            let columns = sheet.summary.columns.filter { !$0.isSensitive }
            let coded = columns.compactMap { col in AuditField.parse(col.oid ?? col.name).map { (col, $0) } }
            let raws = columns.filter { $0.suggestedCodingType != nil || $0.name == "VERBATIM" }
            func group(_ col: ListingColumn) -> String {
                (col.suggestedCodingType?.rawValue ?? "") + (col.oid ?? col.name).filter(\.isNumber)
            }
            var groups = Set(raws.map(group)).union(coded.map { $0.1.prefix })
            if groups.count > 1 { groups.remove("") }
            for key in groups.sorted() {
                let fields = coded.filter { $0.1.prefix == key || (groups.count == 1 && $0.1.prefix.isEmpty) }
                let raw = raws.first { group($0) == key } ?? (raws.count == 1 && groups.count == 1 ? raws.first : nil)
                let type = columns.first { $0.name == "TERM_TYPE" }
                let metas = columns.filter(\.suggestedMetadata)
                for row in sheet.rows {
                    try Task.checkCancellation()
                    let term = raw.flatMap { row.cells[$0.index] } ?? ""
                    let domain =
                        type.flatMap { row.cells[$0.index] }.flatMap(CodingType.init(rawValue:)) ?? raw?.suggestedCodingType
                        ?? CodingType(rawValue: key.filter(\.isLetter)) ?? .other
                    let values = fields.compactMap { c, f -> (String, AuditField, String)? in
                        guard let value = row.cells[c.index], !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        else { return nil }
                        return ("\(c.displayName)[\(c.index+1)]", f, value)
                    }
                    guard !term.isEmpty || !values.isEmpty else { continue }
                    let context = ClinicalProjection(
                        metas.map { ($0.displayName, row.cells[$0.index] ?? "") }, domain: domain.rawValue)
                    let id = ReviewRowID(batch: batch, sheet: sheet.summary.name, row: row.number, group: key, column:raw?.index ?? fields.first?.0.index ?? -1)
                    result.append(Self.check(id, domain, term, values, context.fields, engine))
                }
            }
        }
        let focused = ListingDocument(sourceFilename:document.sourceFilename,
            sheets:source.filter { names.contains($0.summary.name) },limits:document.limits,source:document.source)
        var columns = focused.defaultCodingSelection()
        for summary in focused.summaries where !columns.contains(where:{ $0.sheetName == summary.name }) {
            for row in result where row.id.sheet == summary.name && row.id.column >= 0 {
                guard !columns.contains(where:{ $0.sheetName == summary.name && $0.columnIndex == row.id.column }) else { continue }
                columns.append(.init(sheetName:summary.name,columnIndex:row.id.column,codingType:row.domain))
            }
        }
        return (result,try ListingParser.extract(focused,columnOverrides:columns))
    }

    static func coded(_ effective:[EffectiveOccurrence], reader:Mdx2Reader, batch:UUID) throws -> [AuditRow] {
        let engine = SearchEngine(reader:reader)
        var result = [AuditRow]()
        for item in effective {
            try Task.checkCancellation()
            let o = item.occurrence, row = item.row, decision = item.decision
            let id = ReviewRowID(batch:batch,sheet:o.sheet,row:o.row,group:"\(row.domain.rawValue).\(o.column)",column:o.column)
            var fields = [(String,AuditField,String)]()
            if row.status.exportable {
                for (level,code) in [(TermLevel.llt,decision.lltCode),(.pt,decision.ptCode),(.soc,decision.primarySOCCode)] {
                    guard let code else { throw CodingError.invalidTerm }
                    fields.append((String(describing:level).uppercased()+"CODE",
                        AuditField(prefix:"",level:level,code:true,reported:false),String(code)))
                }
            }
            result.append(Self.check(id,row.domain,row.rawTerm,fields,o.projection(for:row.domain).fields,engine))
        }
        return result
    }

    static func inspect(_ listing:ListingExtraction, reader:Mdx2Reader, batch:UUID, bindings explicit:[ColumnReference:[Int]] = [:], checkRows:Bool = true) throws -> ([AuditRow],[ColumnReference:[Int]]) {
        let engine = SearchEngine(reader:reader)
        var result = [AuditRow](), bindings = [ColumnReference:[Int]]()
        guard Set(explicit.keys).isSubset(of:Set(listing.columnOverrides.map(\.reference))) else {
            throw ListingError.invalidColumn("请核对原话列与原编码列的对应关系。")
        }
        for sheet in listing.sheetStore?.sheets ?? [] {
            let targets = listing.columnOverrides.filter { $0.sheetName == sheet.sheetName }
            let coded = sheet.columns.filter { !$0.isSensitive }.compactMap { c in
                AuditField.parse(c.oid ?? c.title).map { (c,$0) }
            }
            let groups = targets.map { target in
                let column = sheet.columns[target.columnIndex]
                return target.codingType.rawValue + (column.oid ?? column.title).filter(\.isNumber)
            }
            var claimed = Set<Int>()
            for (target,group) in zip(targets,groups) {
                let mapped = explicit[target.reference]
                let fields = coded.filter { field in
                    if let mapped { return mapped.contains(field.0.index) }
                    return field.1.matches(group,domain:target.codingType,groups:groups)
                }
                guard fields.allSatisfy({ claimed.insert($0.0.index).inserted }) else {
                    throw ListingError.invalidColumn("同一编码列不能同时关联多个原话列。")
                }
                if let mapped, fields.count != mapped.count {
                    throw ListingError.invalidColumn("原编码列重复、缺失或含隐私信息，请重新选择。")
                }
                guard !fields.isEmpty else { continue }
                bindings[target.reference] = fields.map { $0.0.index }
                guard checkRows, sheet.rows.contains(where:{ row in
                    fields.contains { !row.cells[$0.0.index].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
                }) else { continue }
                for row in sheet.rows {
                    try Task.checkCancellation()
                    let values = try fields.compactMap { col, field -> (String,AuditField,String)? in
                        let value = row.cells[col.index]
                        if value.hasPrefix("[ExcelError] ") {
                            throw ListingCellError(sheetName: sheet.sheetName, originalRowNumber: row.originalRowNumber, columnIndex: col.index)
                        }
                        guard !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
                        return ("\(col.title)[\(col.index+1)]",field,value)
                    }
                    guard !values.isEmpty || row.termIDs[target.columnIndex] != nil else { continue }
                    let id = ReviewRowID(batch:batch,sheet:sheet.sheetName,row:row.originalRowNumber,group:group,column:target.columnIndex)
                    let meta = listing.selectedMetaColumns.filter { $0.sheetName == sheet.sheetName }.map {
                        (sheet.columns[$0.columnIndex].title,row.cells[$0.columnIndex])
                    }
                    let context = ClinicalProjection(meta,domain:target.codingType.rawValue)
                    let raw = fields.contains(where:{ $0.0.index == target.columnIndex }) ? "" : row.cells[target.columnIndex]
                    result.append(check(id,target.codingType,raw,values,context.fields,engine))
                }
            }
            if checkRows, let missing = coded.first(where:{ field in
                !claimed.contains(field.0.index) && sheet.rows.contains { !$0.cells[field.0.index].trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
            }) {
                throw ListingError.invalidColumn("\(sheet.sheetName) 第 \(missing.0.index + 1) 列已有编码，请先指定对应原话列。")
            }
        }
        return (result,bindings)
    }

    private static func check(
        _ id: ReviewRowID, _ domain: CodingType, _ raw: String, _ values: [(String, AuditField, String)],
        _ context: [String: String], _ engine: SearchEngine
    ) -> AuditRow {
        let reader = engine.reader
        var findings = [AuditFinding]()
        func add(_ risk: CodingRisk, _ reason: String) {
            let finding = AuditFinding(risk: risk, reason: reason)
            if !findings.contains(finding) { findings.append(finding) }
        }
        func resolve(_ level: TermLevel, reported: Bool = false) -> [MedDRATerm] {
            var matches: [MedDRATerm]?
            for (_, field, value) in values where field.level == level && field.reported == reported {
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                let terms: [MedDRATerm]
                if field.code || text.allSatisfy(\.isNumber) {
                    terms =
                        text.utf8.count == 8 && text.utf8.allSatisfy({ (48...57).contains($0) })
                        ? UInt32(text).flatMap { reader.term(code: $0, level: level) }.map { [$0] } ?? [] : []
                } else {
                    let n = ClinicalLinguistics.normalize(text)
                    terms = reader.table.ids("n:" + n).compactMap { reader.term(at: Int($0)) }.filter { $0.level == level }
                    if terms.isEmpty {
                        let zh = text.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
                        if !reader.roots().contains(where: { !(zh ? $0.zh : $0.en).isEmpty }) {
                            add(.p2, zh ? "请载入中文词典核对名称" : "请载入英文词典核对名称")
                            continue
                        }
                    }
                }
                if terms.isEmpty { add(reported ? .p2 : .p0, "当前版本查不到该 " + String(describing: level).uppercased()) }
                let intersection = matches?.filter(terms.contains) ?? terms
                if intersection.isEmpty && !terms.isEmpty && matches?.isEmpty == false { add(.p0, "编码与名称不一致") }
                matches = intersection
            }
            return matches ?? []
        }
        var llts = resolve(.llt)
        var pts = resolve(.pt)
        let socs = resolve(.soc)
        let reported = resolve(.soc, reported: true)
        if values.isEmpty {
            add(.p1, "缺少编码")
        } else if !values.contains(where: { $0.1.level == .llt }) {
            add(.p2, "未提供 LLT")
        }
        if raw.isEmpty { add(.p2, "缺少原始表述，无法判断编码是否合适") }
        if !llts.isEmpty && !pts.isEmpty {
            let intersection = llts.filter { l in pts.contains { $0.code == l.parentPT } }
            if intersection.isEmpty { add(.p0, "所填 PT 与该 LLT 的归属不同") } else { llts = intersection }
        }
        if !socs.isEmpty {
            func narrow(_ choices: inout [MedDRATerm]) {
                guard !choices.isEmpty else { return }
                let filtered = choices.filter { t in socs.contains { $0.code == t.primarySOC } }
                if filtered.isEmpty { add(.p0, "所填主 SOC 与词典不一致") } else { choices = filtered }
            }
            narrow(&llts)
            narrow(&pts)
        }
        if !llts.isEmpty && llts.allSatisfy({ !$0.current }) { add(.p0, "非现行 LLT") }
        if llts.count > 1 || (llts.isEmpty && pts.count > 1) || socs.count > 1 { add(.p2, "名称对应多个编码，请核对英文名和 PT") }
        let parents = Set(llts.map(\.parentPT))
        let pt = parents.count == 1 ? reader.term(code: parents.first!, level: .pt) : (pts.count == 1 ? pts.first : nil)
        let soc = pt.flatMap { reader.term(code: $0.primarySOC, level: .soc) }
        if !reported.isEmpty, let soc, !reported.contains(soc) { add(.p2, "报告分类与主 SOC 不同") }
        if !raw.isEmpty {
            var options = SearchOptions()
            options.levels = [.llt]
            options.includeSMQ = false
            let response = engine.search(raw, options: options)
            if response.compoundAlert != nil { add(.p1, "可能漏编其他事件") }
            let direction = SearchEngine.direction(raw.lowercased())
            if let pt, direction != 0,
                [pt.zh, pt.en.lowercased()].contains(where: { SearchEngine.direction($0) == -direction })
            {
                add(.p1, "原话与编码的升降方向相反")
            }
            if let soc, let top = response.hits.first, top.score >= 90, top.term.primarySOC != soc.code {
                if [top.term.primarySOC, soc.code].contains(10_022_891) { add(.p1, "请区分检查结果与临床诊断") } else { add(.p2, "原话候选与原编码所属系统不同") }
            }
        }
        func submitted(_ level: TermLevel) -> UInt32? {
            for (_, field, value) in values where field.level == level {
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if text.utf8.count == 8 && text.utf8.allSatisfy({ (48...57).contains($0) }) { return UInt32(text) }
            }
            return nil
        }
        var fields = [String:String]()
        for (_,field,value) in values where !field.reported {
            let name = field.level == .llt ? "llt" : field.level == .pt ? "pt" : "soc"
            let key = name + (field.code || value.allSatisfy(\.isNumber) ? "Code" : "Name")
            fields[key] = fields[key].map { $0 + " / " + value } ?? value
        }
        return AuditRow(
            id: id, domain: domain, rawTerm: raw, submittedLLT: submitted(.llt), submittedPT: submitted(.pt),
            original: Dictionary(uniqueKeysWithValues: values.map { ($0.0, $0.2) }),
            submittedFields: fields, findings: findings, candidates: llts, pt: pt, soc: soc, context: context)
    }

    static func consistency(rows:[AuditRow], resolutions:[ReviewRowID:AuditResolution], reader:Mdx2Reader) -> [ConsistencyGroup] {
        let lookup = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id,$0) })
        struct Key: Hashable { let domain: CodingType, value: String }
        var byText = [Key: [(ReviewRowID, String)]]()
        var byCode = byText
        for row in rows where !row.rawTerm.isEmpty {
            let raw = ClinicalLinguistics.normalize(row.rawTerm)
            let code = resolutions[row.id]?.lltCode ?? row.submittedLLT ?? row.llt?.code
            if let code { byCode[Key(domain: row.domain, value: String(code)), default: []].append((row.id, raw)) }
            let pt =
                resolutions[row.id]?.lltCode.flatMap { reader.term(code: $0, level: .llt)?.parentPT }
                ?? row.submittedPT ?? row.pt?.code
            if let value = code.map({ "LLT\($0)" }) ?? pt.map({ "PT\($0)" }) {
                let pair = value + (pt.map { "/PT\($0)" } ?? "")
                byText[Key(domain: row.domain, value: raw), default: []].append((row.id, pair))
            }
        }
        var result = [ConsistencyGroup]()
        for (table, kind) in [(byText, ConsistencyGroup.Kind.differentCodes), (byCode, .differentTerms)] {
            for (key, entries) in table where Set(entries.map(\.1)).count > 1 {
                result.append(.init(domain: key.domain, kind: kind, ids: entries.map(\.0)))
            }
        }
        return result.sorted { lookup[$0.ids[0]]! < lookup[$1.ids[0]]! }
    }

}

/// Compatibility view of the same session. All decisions and undo history belong to CodingSession.
public final class AuditEngine: Sendable {
    public let session: CodingSession, rows: [AuditRow]
    let reader: Mdx2Reader, lookup: [ReviewRowID:Int]
    public var dictionary: DictionaryIdentity { session.dictionary }
    public var unsaved: UnsavedFlag { session.unsaved }
    public var editRevision: UInt64 { get async { await session.editRevision } }
    public var savedRevision: UInt64 { get async { await session.savedRevision } }
    public var isDirty: Bool { get async { await session.isDirty } }
    public var resolutions: [ReviewRowID:AuditResolution] { get async { await session.reviewResolutions(rows) } }
    init(session:CodingSession,rows:[AuditRow],reader:Mdx2Reader) {
        self.session = session
        self.rows = rows
        self.reader = reader
        lookup = Dictionary(uniqueKeysWithValues:rows.enumerated().map { ($1.id,$0) })
    }
    public convenience init(document: ListingDocument, reader:Mdx2Reader, sheets:Set<String>? = nil) throws {
        let batch = UUID(), names = sheets ?? document.defaultAuditSelection()
        let (rows,listing) = try AuditCheck.parse(document:document,reader:reader,sheets:names,batch:batch)
        let session = try CodingSession(listing:listing,reader:reader,batchID:batch,reviewRows:rows)
        self.init(session:session,rows:rows,reader:reader)
    }
    public func consistency() async -> [ConsistencyGroup] {
        AuditCheck.consistency(rows:rows,resolutions:await resolutions,reader:reader)
    }
    public func apply(ids:Set<ReviewRowID>,lltCode:UInt32?,note:String = "") async throws {
        try await session.review(rows:ids.compactMap { lookup[$0].map { rows[$0] } }, count:ids.count, code:lltCode,note:note)
    }
    public func clearResolution(id:ReviewRowID) async { await session.clearReview(id) }
    public func undoResolution(id:ReviewRowID) async { await session.undoReview(id) }
    public func undo() async { try? await session.undoRowOverride() }

    public func proposeAI(rowID:ReviewRowID,client:LLMClient) async throws -> AIRecommendation? {
        guard client.enabled else { return nil }
        guard let i = lookup[rowID], !rows[i].rawTerm.isEmpty else { throw CodingError.invalidTerm }
        let row = rows[i], revision = await editRevision
        var options = SearchOptions()
        options.levels = [.llt]; options.includeSMQ = false
        let result = SearchEngine(reader:reader).search(row.rawTerm,options:options)
        guard result.compoundAlert == nil else { throw CodingError.invalidDecision("可能有多项事件，请核实是否需要拆分。") }
        let suggestion = try await client.recommend(rawTerm:row.rawTerm,domain:row.domain,hits:result.hits,reader:reader)
        guard revision == (await editRevision) else { throw CodingError.superseded }
        return suggestion
    }

    public func csv(ids: Set<ReviewRowID>, queriesOnly: Bool = false) async throws -> Data {
        let resolutions = await resolutions
        guard ids.allSatisfy({ lookup[$0] != nil }) else { throw CodingError.invalidTerm }
        var data = Data([0xef, 0xbb, 0xbf])
        let context = Array(ListingParser.clinicalColumns.dropFirst())
        data.append(
            CSVExporter.line(CSVExporter.standard + context + ["来源Sheet", "原始行号", "列组", "原编码", "核查版本", "风险", "发现", "备注"]))
        for row in rows where ids.contains(row.id) {
            let action = resolutions[row.id]
            if queriesOnly && action?.query != true { continue }
            let llt = action?.lltCode.flatMap { reader.term(code: $0, level: .llt) } ?? row.llt
            let pt = llt.flatMap { reader.term(code: $0.parentPT, level: .pt) } ?? row.pt
            let soc = pt.flatMap { reader.term(code: $0.primarySOC, level: .soc) }
            var line = [row.context["SUBJID"] ?? "", row.rawTerm]
            for term in [llt, pt, soc] {
                line += [term.map { String($0.code) } ?? "", term.map { $0.zh.isEmpty ? $0.en : $0.zh } ?? ""]
            }
            line += [action?.kind.rawValue ?? "原记录", row.domain.rawValue]
            line += context.map { row.context[$0] ?? "" }
            let original = row.original.keys.sorted().map { $0 + "=" + row.original[$0]! }.joined(separator: " | ")
            line += [
                row.id.sheet, String(row.id.row), row.id.group, original, dictionary.version, row.risk.rawValue,
                row.findings.map(\.reason).joined(separator: "、"), action?.note ?? "",
            ]
            data.append(CSVExporter.line(line))
        }
        return data
    }
}

extension AuditEngine {
    public func saveDecision(id: ReviewRowID, to store: DecisionStore, rationale: String) async throws {
        let resolutions = await resolutions
        guard let i = lookup[id], resolutions[id]?.query != true,
            let code = resolutions[id]?.lltCode ?? rows[i].llt?.code
        else { throw CodingError.invalidTerm }
        try await store.save(
            domain: rows[i].domain, rawTerm: rows[i].rawTerm, lltCode: code, rationale: rationale, reader: reader)
    }

    public func export(to directory: URL, ids: Set<ReviewRowID>) async throws {
        let revision = await editRevision
        let temp = directory.deletingLastPathComponent().appending(path: UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        try await csv(ids: ids).write(to: temp.appending(path: "audit_report.csv"))
        try await csv(ids: ids, queriesOnly: true).write(to: temp.appending(path: "queries.csv"))
        try Task.checkCancellation()
        guard revision == (await editRevision) else { throw CodingError.superseded }
        try fm.moveItem(at: temp, to: directory)
        if ids == Set(rows.map(\.id)) {
            await session.markSaved(revision:revision)
        }
    }
}
