import Foundation
import CoreFoundation
import CryptoKit

/// Coordinates match SheetRowHandle (one-based original row, zero-based column).
public struct ListingCellError: LocalizedError, Equatable, Sendable {
    public let sheetName: String, originalRowNumber: Int, columnIndex: Int
    public var errorDescription: String? {
        "工作表「\(sheetName)」第 \(originalRowNumber) 行第 \(columnIndex + 1) 列存在 Excel 错误单元格，请修正后导入。"
    }
}

public enum ListingError: Error, LocalizedError, Equatable {
    case invalidFile(String), unsafeContent(String), limitExceeded(String), invalidColumn(String)
    public var errorDescription: String? {
        switch self { case .invalidFile(let s), .unsafeContent(let s), .limitExceeded(let s), .invalidColumn(let s): return s }
    }
}
public struct ImportLimits: Sendable {
    public let maxUncompressedBytes: Int
    public let maxSheets: Int
    public let maxRowsPerSheet: Int
    public let maxUniqueTerms: Int
    public let maxOccurrences: Int
    public init(maxUncompressedBytes: Int = 512 * 1024 * 1024, maxSheets: Int = 256,
                maxRowsPerSheet: Int = 200_000, maxUniqueTerms: Int = 20_000, maxOccurrences: Int = 100_000) {
        self.maxUncompressedBytes = min(max(1, maxUncompressedBytes), 512 * 1024 * 1024)
        self.maxSheets = min(max(1, maxSheets), 256)
        self.maxRowsPerSheet = min(max(1, maxRowsPerSheet), 200_000)
        self.maxUniqueTerms = min(max(1, maxUniqueTerms), 20_000)
        self.maxOccurrences = min(max(1, maxOccurrences), 100_000)
    }
}
public enum CodingType: String, Codable, CaseIterable, Sendable {
    public static let alr = Self.allergy
    case ae = "AE", mh = "MH", sh = "SH", pr = "PR", cm = "CM", ah = "AH", allergy = "ALR", ds = "DS", procedure = "PROCEDURE", other = "OTHER"
}
public struct ColumnReference: Codable, Hashable, Sendable {
    public let sheetName: String
    public let columnIndex: Int
    public init(sheetName: String, columnIndex: Int) { self.sheetName = sheetName; self.columnIndex = columnIndex }
}
public struct ColumnOverride: Codable, Equatable, Sendable {
    public let sheetName: String
    public let columnIndex: Int
    public let codingType: CodingType
    public var reference: ColumnReference { ColumnReference(sheetName: sheetName, columnIndex: columnIndex) }
    public init(sheetName: String, columnIndex: Int, codingType: CodingType) {
        self.sheetName = sheetName; self.columnIndex = columnIndex; self.codingType = codingType
    }
}
public enum ListingColumnRole: String, Sendable { case privateField, existingCoding, requiresExplicitSelection, recommendedTerm, metadata, other }
public struct ListingColumn: Sendable {
    public let index: Int
    public let name: String
    public let oid: String?
    public let isSensitive: Bool
    public let suggestedCodingType: CodingType?
    public let suggestedMetadata: Bool
    public var role: ListingColumnRole {
        if isSensitive { return .privateField }
        if ListingParser.isCodingReference(oid ?? name) { return .existingCoding }
        if ["CMTERM","MHATRT","SHREAS","MHPADESC"].contains(oid ?? name) { return .requiresExplicitSelection }
        if suggestedCodingType != nil { return .recommendedTerm }
        return suggestedMetadata ? .metadata : .other
    }
    public internal(set) var suspectedLabResults = false
    public var selectionHint:String? { suspectedLabResults ? "疑似检验结果表（相邻含结果/单位列）" : nil }
    public var displayName: String {
        guard let oid else { return name }
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        let id = oid.uppercased()
        return title == id || title.hasSuffix("(\(id))") || title.hasSuffix("（\(id)）") ? name : "\(name) (\(oid))"
    }
}
public struct SheetSummary: Sendable {
    public let name: String
    public let columns: [ListingColumn]
    public let headerRows: [Int]
    public let dataRowCount: Int
    public var isDirectory = false
    public var headersVerified: Bool = false
    public var rowCountIsComplete: Bool = false
    public var suggestedColumns: [ColumnOverride] {
        guard !isDirectory else { return [] }
        return columns.compactMap { column in
            guard !column.isSensitive, let domain = column.suggestedCodingType else { return nil }
            return ColumnOverride(sheetName: name, columnIndex: column.index, codingType: domain)
        }
    }
    public internal(set) var populatedCodingColumns = Set<Int>()
    fileprivate var hasAuditColumns: Bool { !isDirectory && !populatedCodingColumns.isEmpty }
    public var requiresHeaderConfirmation: Bool { !headersVerified && columns.contains { $0.oid == nil || $0.name.hasPrefix("列") } }
}
struct ListingRow: Sendable { let number: Int; let cells: [Int: String] }
struct ParsedSheet: Sendable { var summary: SheetSummary; let rows: [ListingRow]; var headers = [ListingRow](); var part: String? }
public struct ListingDocument: Sendable {
    public let sourceFilename: String
    let sheets: [ParsedSheet]
    let limits: ImportLimits
    var source: WorkbookSource?
    var workbookData: Data? = nil
    public var summaries: [SheetSummary] { sheets.map(\.summary) }
    public var suggestedColumns: [ColumnOverride] { defaultCodingSelection() }
    public func defaultCodingSelection() -> [ColumnOverride] { summaries.flatMap(\.suggestedColumns) }
    public func defaultAuditSelection() -> Set<String> { Set(summaries.filter(\.hasAuditColumns).map(\.name)) }
    public var defaultWorkbenchMode: WorkbenchMode {
        let selected = Set(defaultCodingSelection().map(\.sheetName))
        return summaries.contains { $0.hasAuditColumns && (selected.isEmpty || selected.contains($0.name)) } ? .review : .coding
    }

    /// Report nonempty code columns without exactly one selected source.
    public func unpairedCodingColumns(for targets: [ColumnOverride], bindings: [ColumnReference:[Int]] = [:]) -> Set<ColumnReference> {
        var unpaired = Set<ColumnReference>()
        for sheet in summaries where sheet.hasAuditColumns {
            let selected = targets.filter { $0.sheetName == sheet.name && sheet.columns.indices.contains($0.columnIndex) }
            let groups = selected.map { target in
                let column = sheet.columns[target.columnIndex]
                return target.codingType.rawValue + (column.oid ?? column.name).filter(\.isNumber)
            }
            for index in sheet.populatedCodingColumns {
                let column = sheet.columns[index]
                guard let field = AuditField.parse(column.oid ?? column.name) else { continue }
                let count = selected.indices.filter { i in
                    if let explicit = bindings[selected[i].reference] { return explicit.contains(index) }
                    return field.matches(groups[i], domain:selected[i].codingType, groups:groups)
                }.count
                if count != 1 { unpaired.insert(.init(sheetName:sheet.name,columnIndex:index)) }
            }
        }
        return unpaired
    }
    public var suggestedMetaColumns: [ColumnReference] {
        suggestedMetaColumns(for: suggestedColumns)
    }
    func suggestedMetaColumns(for targets: [ColumnOverride]) -> [ColumnReference] {
        let names = Set(targets.map(\.sheetName))
        return sheets.filter { names.contains($0.summary.name) }.flatMap { sheet in
            sheet.summary.columns.filter(\.suggestedMetadata).map {
                ColumnReference(sheetName: sheet.summary.name, columnIndex: $0.index)
            }
        }
    }
}
public struct MetadataValue: Codable, Equatable, Sendable {
    public let column: ColumnReference
    public let name: String
    public let value: String
}
public struct ListingOccurrence: Codable, Equatable, Sendable {
    public let sheet: String
    public let column: Int
    public let row: Int
    public let metadata: [MetadataValue]
    public internal(set) var sourceDomain: String?
}
public struct ListingTerm: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let rawTerm: String
    public let codingType: CodingType
    public let occurrences: [ListingOccurrence]
    static func key(_ raw: String, _ type: CodingType) -> String {
        SHA256.hash(data: Data((type.rawValue + "\u{0}" + raw).utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
public struct ListingExtraction: Sendable {
    public let sourceFilename: String
    public let columnOverrides: [ColumnOverride]
    public let selectedMetaColumns: [ColumnReference]
    public let terms: [ListingTerm]
    public internal(set) var sheetStore: SheetStore?
    public internal(set) var source: WorkbookSource?
    public var occurrenceCount: Int { terms.reduce(0) { $0 + $1.occurrences.count } }

    // Older drafts have no headers. Their metadata names are checked separately by DraftPack.
    func validateColumnRoles() throws {
        guard let sheetStore else { return }
        let selected = Set(columnOverrides.map(\.reference) + selectedMetaColumns)
        for sheet in sheetStore.sheets {
            for column in sheet.columns where selected.contains(.init(sheetName:sheet.sheetName,columnIndex:column.index)) {
                guard !column.isSensitive, !ListingParser.isSensitiveHeader(column.title) else {
                    throw ListingError.unsafeContent("隐私列不能用于编码、溯源或 AI 辨析。")
                }
            }
        }
    }
}

public enum ListingParser {
    static func key(_ s: String) -> String {
        if s.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) { return s }
        return s.precomposedStringWithCompatibilityMapping.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
    static let oidTypes: [String: CodingType] = ["AETERM": .ae, "MHTERM": .mh, "AHTERM": .ah, "ALRTERM": .alr, "DSTERM": .ds, "PRTERM": .pr, "SHTERM": .sh, "PRTRT": .pr, "MHARSN": .alr, "AHSP": .alr]
    static func oidType(_ oid:String)->CodingType? {
        let normalized=oid.uppercased()
        if let type=oidTypes[normalized] { return type }
        // EDC forms can number the domain or the field, e.g. MH1TERM or MHTERM2.
        for (domain,type) in [("AE",CodingType.ae),("MH",.mh),("SH",.sh),("PR",.pr),("AH",.ah),("ALR",.alr)] {
            guard normalized.hasPrefix(domain) else { continue }
            let suffix=String(normalized.dropFirst(domain.count))
            let digits=suffix.prefix { $0.isASCII && $0.isNumber }
            let field = digits.isEmpty ? suffix.prefix { $0.isLetter } : suffix.dropFirst(digits.count)
            let number = digits.isEmpty ? suffix.dropFirst(field.count) : digits
            if !number.isEmpty && number.allSatisfy({ $0.isASCII && $0.isNumber }) &&
                (field=="TERM" || (domain=="PR" && field=="TRT")) { return type }
        }
        return nil
    }
    // Shared by listing projection, baseline import and the WHODrug interchange columns.
    static let clinicalColumns = ["SUBJID", "AESPID", "START_DATE", "END_DATE", "SERIOUS", "SEVERITY", "RELATIONSHIP"]
    static let clinicalAliases: [String:String] = {
        let groups = [
            ["SUBJID", "USUBJID", "Subject", "Subject ID", "Subject No", "Subject Number", "Subject Code", "SubjNo",
             "Screening No", "Screen No", "SCRNO", "Participant ID", "参与者编号", "参与者ID", "参与者代码", "受试者筛选编号", "筛选编号", "受试者ID", "受试者代码", "受试者号", "受试者编号", "筛选号"],
            ["AESPID", "MHSPID", "事件编号", "不良事件编号", "AESEQ", "MHSEQ", "序号"],
            ["START_DATE", "AESTDAT", "AESTDTC", "MHSTDAT", "MHSTDTC", "开始日期", "最早开始日期", "起始日期", "发生日期"],
            ["END_DATE", "AEENDAT", "AEENDTC", "MHENDAT", "MHENDTC", "结束日期", "停止日期", "转归日期"],
            ["SERIOUS", "AESER", "AESERYN", "SAEYN", "是否SAE", "是否为SAE", "是否严重不良事件", "是否为严重不良事件", "严重不良事件", "严重性"],
            ["SEVERITY", "AESEV", "AETOXGR", "严重程度", "CTCAE分级", "CTCAE等级", "毒性分级", "不良事件分级"],
            ["RELATIONSHIP", "AEREL", "与试验药物相关性", "与试验药物的关系", "与研究药物的关系", "与研究药物相关性", "因果关系"]
        ]
        return Dictionary(uniqueKeysWithValues: groups.flatMap { group in group.map { (key($0), group[0]) } })
    }()
    static let domains = ["ALR", "AE", "MH", "PR", "SH", "AH", "DS", "CM"]
    static let domainFields = ["SPID":"AESPID", "SEQ":"AESPID", "STDAT":"START_DATE", "STDTC":"START_DATE",
                               "ENDAT":"END_DATE", "ENDTC":"END_DATE", "SER":"SERIOUS", "SERYN":"SERIOUS",
                               "SEV":"SEVERITY", "TOXGR":"SEVERITY", "REL":"RELATIONSHIP"]
    static func domainField(_ oid: String) -> (domain: String, suffix: String, field: String)? {
        guard let domain = domains.first(where: oid.hasPrefix) else { return nil }
        // Accept numbered forms (MH1STDAT), never follow-up flags (AESEV2).
        let suffix = String(oid.dropFirst(domain.count).drop(while: { $0.isNumber }))
        guard let field = domainFields[suffix] else { return nil }
        return (domain, suffix, field)
    }
    static func clinicalColumn(_ name: String) -> String? {
        let normalized = key(name)
        if let field = clinicalAliases[normalized] ?? domainField(normalized)?.field { return field }
        guard name.contains(where: { "（([/".contains($0) }) else { return nil }
        if ["首次筛选", "原筛选", "旧编号", "重筛", "DSSUBJID", "PREVIOUS", "PRIOR", "ORIGINAL"].contains(where: normalized.contains) { return nil }
        if let oid = extractOID(name), let field = clinicalColumn(oid) { return field }
        let label = name.components(separatedBy: " / ").last ?? name
        return clinicalAliases[key(String(label.prefix { !"([（".contains($0) }))]
    }
    static let metaNames: Set<String> = Set(["项目编号", "中心编号", "表单编号", "受试者编号", "筛选号", "访视", "行号", "STUDYID", "SITEID", "USUBJID", "SUBJID", "VISIT", "VISITNUM", "FORM", "FOLDER", "AESPID", "MHSPID", "AESTDAT", "MHSTDAT"]).union(clinicalAliases.keys)
    public static func isSensitiveHeader(_ name: String) -> Bool {
        let k = key(name)
        let sensitive = [
            "护照", "证件", "身份证", "身份号码", "首字母", "姓名", "电子信箱", "信箱", "联系方式", "联络方式",
            "手机", "电话", "邮箱", "电子邮件", "地址", "住址", "出生日期", "出生年月", "生日", "患者名", "受试者名",
            "病人名", "受试者缩写", "患者缩写", "PASSPORT", "IDCARD", "NATIONALID", "IDENTITYNO", "IDENTITYNUMBER",
            "INITIALS", "SUBJECTINIT", "PATIENTINIT", "SUBJINIT", "EMAIL", "PHONE", "MOBILE", "CONTACTNUMBER",
            "CONTACTDETAIL", "ELECTRONICMAIL", "ADDRESS", "DOB", "BIRTH", "BRTHDTC"
        ]
        if sensitive.contains(where:k.contains) { return true }
        if ["TEL","TELNO","TELNUMBER","HOMETEL","WORKTEL","SUBJTEL","PATIENTTEL","SUBJECTTEL","FAX","INITIAL"].contains(k)
            || name.range(of: #"(?i)(?:^|[^A-Z])(?:TEL|FAX|INITIAL)(?:$|[^A-Z])"#, options:.regularExpression) != nil { return true }
        if AuditField.parse(k) != nil { return false }
        if ["FORMNAME","SHEETNAME","SHEETNAMEFORMOID","DATASETNAME","SASDATASETNAME","VARIABLENAME"].contains(k) { return false }
        let safeNames: Set<String> = ["AENAME", "ADVERSEEVENTNAME", "DISEASENAME", "PROCEDURENAME", "TERMNAME"]
        let personKey = safeNames.reduce(k) { $0.replacingOccurrences(of: $1, with: "") }
        return personKey.contains("NAME")
    }
    static func inferType(_ name: String) -> CodingType? {
        let k = key(extractOID(name) ?? name)
        if isCodingReference(name) { return nil }
        if ["CMTERM","MHATRT","SHREAS","MHPADESC"].contains(k) { return nil }
        if let type = oidType(k) { return type }
        let chinese: [String: CodingType] = ["不良事件名称": .ae, "不良事件": .ae, "AE名称": .ae, "AENAME": .ae, "ADVERSEEVENTNAME": .ae,
            "既往病史": .mh, "病史名称": .mh, "疾病名称": .mh, "伴随疾病": .mh, "病史": .mh, "过敏史": .alr,
            "治疗措施": .pr, "治疗名称": .pr, "过敏反应": .alr, "手术操作名称": .procedure, "操作名称": .procedure, "手术名称": .sh]
        let label=name.precomposedStringWithCompatibilityMapping.components(separatedBy:CharacterSet(charactersIn:"([")).first ?? name
        return chinese[k] ?? chinese[key(label)]
    }
    static func extractOID(_ name: String) -> String? {
        let normalized = name.precomposedStringWithCompatibilityMapping
        let pieces = normalized.components(separatedBy: CharacterSet(charactersIn: "()[]"))
        return pieces.dropFirst().first { $0.range(of:"^[A-Z][A-Z0-9_]{1,31}$",options:.regularExpression) != nil }
    }
    public static func isCodingReference(_ name: String) -> Bool {
        let oid = (extractOID(name) ?? name).uppercased()
        if AuditField.parse(oid) != nil { return true }
        if ["AEDECOD","MHDECOD","AEPT","AEBODSYS","AESOC","AELLT","MHPT","MHSOC","MHLLT","首选术语","低位语","系统器官分类",
            "LLT_CODE","LLT_NAME","PT_CODE","PT_NAME","SOC_CODE","SOC_NAME"].contains(oid) { return true }
        return ["LLTTERM","LLTCODE","PTTERM","PTCODE","HLTTERM","HLTCODE","HLGTTERM","HLGTCODE","SOCTERM","SOCCODE","MDRAVER","MDRALANG"].contains(oid) || ["_LLT","_PT","_SOC","_CD"].contains(where:oid.hasSuffix)
    }
    public static func parse(url: URL, limits: ImportLimits = ImportLimits()) throws -> ListingDocument {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= limits.maxUncompressedBytes else { throw ListingError.limitExceeded("文件超过 512 MB 或指定导入上限") }
        var doc = try parse(data: Data(contentsOf: url), filename: url.lastPathComponent, limits: limits)
        doc.source = doc.source.map { WorkbookSource($0.bytes,url:url) }
        return doc
    }
    public static func parse(data: Data, filename: String, limits: ImportLimits = ImportLimits()) throws -> ListingDocument {
        guard data.count <= limits.maxUncompressedBytes else { throw ListingError.limitExceeded("文件超过导入上限") }
        let ext = (filename as NSString).pathExtension.lowercased()
        var sheets: [ParsedSheet]
        switch ext {
        case "xlsx", "xlsm":
            sheets = try XLSXParser.read(data, limits: limits)
            // Preview stops after 32 rows. Only revisit undetermined code columns.
            var pending = [String:Set<Int>]()
            for sheet in sheets where !sheet.summary.isDirectory {
                for col in sheet.summary.columns where !col.isSensitive &&
                    AuditField.parse(col.oid ?? col.name) != nil && !sheet.summary.populatedCodingColumns.contains(col.index) {
                    pending[sheet.summary.name,default:[]].insert(col.index)
                }
            }
            if !pending.isEmpty {
                for full in try XLSXParser.read(data,limits:limits,projection:pending) {
                    if let i = sheets.firstIndex(where:{ $0.summary.name == full.summary.name }) {
                        sheets[i].summary.populatedCodingColumns.formUnion(full.summary.populatedCodingColumns)
                    }
                }
            }
        case "csv", "tsv", "txt":
            let collector = SheetCollector(name: "Sheet1", limits: limits)
            try readDelimited(data, delimiter: ext == "tsv" ? "\t" : nil, limits: limits) { try collector.consume($0) }
            collector.headersVerified = true
            sheets = [try collector.finish()]
        default: throw ListingError.invalidFile("仅支持 XLSX、XLSM、CSV 或 TSV 文件")
        }
        return ListingDocument(sourceFilename: (filename as NSString).lastPathComponent, sheets: sheets, limits: limits, source:WorkbookSource(data,url:nil), workbookData: ["xlsx","xlsm"].contains(ext) ? data : nil)
    }
    /// Complete only selected sheets before the caller confirms their final column mapping.
    public static func prepareSelection(_ document:ListingDocument, sheetNames:Set<String>) throws -> ListingDocument {
        guard sheetNames.isSubset(of:Set(document.summaries.map(\.name))) else { throw ListingError.invalidColumn("所选工作表不存在") }
        guard let data=document.workbookData else { return document }
        let selected=try XLSXParser.read(data,limits:document.limits,projection:Dictionary(uniqueKeysWithValues:sheetNames.map { ($0,Set<Int>()) }),headersOnly:true)
        var byName=Dictionary(uniqueKeysWithValues:selected.map { ($0.summary.name,$0) })
        for sheet in document.summaries { byName[sheet.name]?.summary.populatedCodingColumns.formUnion(sheet.populatedCodingColumns) }
        return ListingDocument(sourceFilename:document.sourceFilename,sheets:document.sheets.map { byName[$0.summary.name] ?? $0 },limits:document.limits,source:document.source,workbookData:data)
    }
    public static func extract(_ document: ListingDocument, columnOverrides: [ColumnOverride]? = nil,
                               selectedMetaColumns: [ColumnReference]? = nil) throws -> ListingExtraction {
        let targets = columnOverrides ?? document.suggestedColumns
        let requested = selectedMetaColumns ?? document.suggestedMetaColumns(for: targets)
        var allColumns = Dictionary(uniqueKeysWithValues: document.sheets.flatMap { s in s.summary.columns.map { (ColumnReference(sheetName: s.summary.name, columnIndex: $0.index), $0) } })
        guard Set(targets.map(\.reference)).count == targets.count, Set(requested).count == requested.count else { throw ListingError.invalidColumn("同一列选择了两次") }
        for ref in targets.map(\.reference) + requested {
            guard let column = allColumns[ref] else { throw ListingError.invalidColumn("所选工作表或列不存在") }
            guard !column.isSensitive else { throw ListingError.unsafeContent("姓名、身份证、电话等隐私列不能用于编码或溯源") }
        }
        let targetSheets = Set(targets.map(\.sheetName))
        let metas = requested.filter { targetSheets.contains($0.sheetName) }
        var order = [String](), raws = [String: (String, CodingType)](), occurrences = [String: [ListingOccurrence]](), count = 0
        let projected: [ParsedSheet]
        if let data = document.workbookData {
            let columns = Dictionary(grouping: targets.map(\.reference) + metas, by: \.sheetName).mapValues { Set($0.map(\.columnIndex)) }
            let coding = Dictionary(grouping:targets,by: \.sheetName).mapValues { Set($0.map(\.columnIndex)) }
            projected = try XLSXParser.read(data, limits:document.limits, projection:columns, codingColumns:coding)
        } else { projected = document.sheets }
        for sheet in projected {
            for column in sheet.summary.columns { allColumns[ColumnReference(sheetName:sheet.summary.name,columnIndex:column.index)] = column }
        }
        for ref in targets.map(\.reference) + metas {
            guard let column=allColumns[ref], !column.isSensitive else { throw ListingError.unsafeContent("完整表头确认存在隐私列，不能提取") }
        }
        for target in targets {
            guard let column = allColumns[target.reference] else { throw ListingError.invalidColumn("所选列不存在") }
            let key = key(column.oid ?? column.name)
            if clinicalColumn(column.displayName) == "SUBJID" || ["SITEID","SITE","CENTERID","STUDYID","中心编号","中心号","受试者编号","项目编号"].contains(key) {
                throw ListingError.unsafeContent("标识列不能作为编码原话")
            }
        }
        for sheet in projected {
            let selected = targets.filter { $0.sheetName == sheet.summary.name }
            let metadata = metas.filter { $0.sheetName == sheet.summary.name }
            for row in sheet.rows {
                try Task.checkCancellation()
                for target in selected {
                    let raw = row.cells[target.columnIndex] ?? ""
                    if raw.hasPrefix("[ExcelError] ") {
                        throw ListingCellError(sheetName: sheet.summary.name, originalRowNumber: row.number, columnIndex: target.columnIndex)
                    }
                    // A code-only review uses its first coded column as a coordinate, never as verbatim.
                    if let col = allColumns[target.reference], AuditField.parse(col.oid ?? col.name) != nil { continue }
                    if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    let id = ListingTerm.key(raw, target.codingType)
                    if raws[id] == nil {
                        guard order.count < document.limits.maxUniqueTerms else { throw ListingError.limitExceeded("不同待编码术语超过 20,000 条或指定上限") }
                        order.append(id); raws[id] = (raw, target.codingType)
                    }
                    count += 1
                    guard count <= document.limits.maxOccurrences else { throw ListingError.limitExceeded("待编码术语出现次数超过 100,000 次或指定上限") }
                    let values = metadata.map { MetadataValue(column: $0, name: allColumns[$0]!.displayName, value: row.cells[$0.columnIndex] ?? "") }
                    var occurrence = ListingOccurrence(sheet: sheet.summary.name, column: target.columnIndex, row: row.number, metadata: values)
                    occurrence.sourceDomain = target.codingType.rawValue
                    occurrences[id, default: []].append(occurrence)
                }
            }
        }
        let terms = order.map { ListingTerm(id: $0, rawTerm: raws[$0]!.0, codingType: raws[$0]!.1, occurrences: occurrences[$0]!) }
        return ListingExtraction(sourceFilename: document.sourceFilename, columnOverrides: targets, selectedMetaColumns: metas, terms: terms, sheetStore:try SheetStore(projected,order:document.summaries.map(\.name),terms:terms),source:document.source)
    }
    // Validate UTF-8 without materializing the entire decoded file. GB18030 also keeps
    // CSV punctuation outside multibyte sequences, so tokenization can operate on bytes.
    static func isUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            if byte < 0x80 { i += 1; continue }
            let length: Int
            switch byte { case 0xc2...0xdf: length = 2; case 0xe0...0xef: length = 3; case 0xf0...0xf4: length = 4; default: return false }
            guard i + length <= bytes.count else { return false }
            for n in 1..<length where !(0x80...0xbf).contains(bytes[i + n]) { return false }
            let second = bytes[i + 1]
            if (byte == 0xe0 && second < 0xa0) || (byte == 0xed && second >= 0xa0) ||
               (byte == 0xf0 && second < 0x90) || (byte == 0xf4 && second >= 0x90) { return false }
            i += length
        }
        return true
    }
    static func readDelimited(_ data: Data, delimiter explicit: Character?, limits: ImportLimits, row: (ListingRow) throws -> Void) throws {
        if data.starts(with:[0xff,0xfe]) || data.starts(with:[0xfe,0xff]) {
            guard let text = String(data:data,encoding:.utf16) else { throw ListingError.invalidFile("UTF-16 文本无效") }
            return try readDelimited(Data(text.utf8),delimiter:explicit,limits:limits,row:row)
        }
        let probe=Array(data.prefix(128))
        let evenZeros=probe.enumerated().filter { $0.offset%2==0 && $0.element==0 }.count
        let oddZeros=probe.enumerated().filter { $0.offset%2==1 && $0.element==0 }.count
        if data.count%2==0 && max(evenZeros,oddZeros)>=max(2,probe.count/8) && evenZeros != oddZeros {
            let encoding:String.Encoding=oddZeros>evenZeros ? .utf16LittleEndian:.utf16BigEndian
            guard let text=String(data:data,encoding:encoding) else { throw ListingError.invalidFile("无法识别文字编码，请另存为 UTF-8 CSV 或 XLSX") }
            return try readDelimited(Data(text.utf8),delimiter:explicit,limits:limits,row:row)
        }
        try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            let encoding: String.Encoding = isUTF8(bytes) ? .utf8 : gb
            var i = data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
            var delimiter: UInt8 = explicit == "\t" ? 9 : 44
            if explicit == nil {
                // Prefer the first recognized header over a report title. Body punctuation alone cannot select a delimiter.
                var j=i, quoted=false, start=i, header:Int?
                var lineCounts:[UInt8:Int]=[9:0,44:0,59:0], records=[[UInt8:Int]]()
                while j<min(bytes.count,i+65536) && records.count<32 {
                    let byte=bytes[j]
                    if byte==34 { quoted.toggle() }
                    if !quoted {
                        if lineCounts[byte] != nil { lineCounts[byte,default:0] += 1 }
                        if byte==10 || byte==13 {
                            if j>start {
                                if header == nil, records.count<8, let line=String(bytes:bytes[start..<j],encoding:encoding) {
                                    let fields=line.split(whereSeparator:{ ",;\t".contains($0) })
                                    let trim=CharacterSet(charactersIn:"\" ")
                                    if fields.contains(where:{ inferType($0.trimmingCharacters(in:trim)) != nil }) { header=records.count }
                                }
                                records.append(lineCounts)
                            }
                            start=j+1;lineCounts=[9:0,44:0,59:0]
                        }
                    }
                    j += 1
                }
                if lineCounts.values.contains(where:{$0>0}) { records.append(lineCounts) }
                func score(_ delimiter:UInt8)->Int {
                    let width=records[header ?? 0][delimiter,default:0]
                    guard width>0 else { return 0 }
                    return records.filter { $0[delimiter]==width }.count*65536 + width
                }
                if !records.isEmpty { delimiter=[UInt8(44),9,59].max { score($0)<score($1) } ?? 44 }
            }
            var cells = [Int: String](), cell = [UInt8](), column = 0, record = 1
            var quoted = false, closedQuote = false, sawAny = false
            func append(_ byte: UInt8) throws {
                guard cell.count < 1_048_576 else { throw ListingError.limitExceeded("单元格内容超过 1 MB") }
                cell.append(byte)
            }
            func endCell() throws {
                guard column < 16_384 else { throw ListingError.limitExceeded("列数超过上限") }
                guard let value = String(bytes: cell, encoding: encoding) else { throw ListingError.invalidFile("文件不是可解析的 UTF-8 或 GB18030 文本") }
                guard value.utf8.count <= 1_048_576 else { throw ListingError.limitExceeded("单元格内容超过 1 MB") }
                cells[column] = value; cell.removeAll(keepingCapacity: true); column += 1; closedQuote = false
            }
            func endRow() throws {
                try Task.checkCancellation(); try endCell()
                guard record <= limits.maxRowsPerSheet else { throw ListingError.limitExceeded("单个工作表超过 200,000 行或指定上限") }
                try row(ListingRow(number: record, cells: cells)); record += 1; cells = [:]; column = 0; sawAny = false
            }
            while i < bytes.count {
                let byte = bytes[i]; i += 1; sawAny = true
                if quoted {
                    if byte == 34 {
                        if i < bytes.count && bytes[i] == 34 { try append(34); i += 1 }
                        else { quoted = false; closedQuote = true }
                    } else { try append(byte) }
                } else if byte == delimiter { try endCell() }
                else if byte == 10 || byte == 13 {
                    if byte == 13 && i < bytes.count && bytes[i] == 10 { i += 1 }
                    try endRow()
                } else if byte == 34 && cell.isEmpty && !closedQuote { quoted = true }
                else {
                    guard !closedQuote else { throw ListingError.invalidFile("CSV 引号后有多余字符") }
                    try append(byte)
                }
            }
            guard !quoted else { throw ListingError.invalidFile("CSV 引号不成对") }
            if sawAny || !cell.isEmpty || !cells.isEmpty { try endRow() }
        }
    }
}

final class SheetCollector {
    let name: String
    let limits: ImportLimits
    private var firstRows = [ListingRow](), columns = [ListingColumn](), headerRows = [Int](), rows = [ListingRow]()
    private var directory = false
    private var initialized = false, lastRow = 0
    private var privateIndices = Set<Int>()
    private var headerSource = [ListingRow]()
    var headersVerified = false
    init(name: String, limits: ImportLimits) { self.name = name; self.limits = limits }
    func consume(_ row: ListingRow) throws {
        guard row.number > lastRow, row.number <= limits.maxRowsPerSheet else { throw ListingError.limitExceeded("工作表行号无效、重复或超过上限") }
        lastRow = row.number
        if !initialized {
            if firstRows.isEmpty && row.cells.values.allSatisfy({ $0.isEmpty }) { return }
            firstRows.append(row)
            if firstRows.count == 8 { initialize() }
        } else { store(row) }
    }
    // Recognize a catalogue by its schema or by distinct form names down a column.
    // Clinical tables can also have Form Name alongside subject and visit identifiers.
    private func isDirectory() -> Bool {
        let keys = Set(firstRows[0].cells.values.map(ListingParser.key))
        let descriptors: Set<String> = ["页面名称","表单名称","变量名称","变量名","变量说明","字段名称","FORMNAME","VARIABLENAME","VARIABLELABEL","DATASET","DOMAIN","SASDATASETNAME"]
        let identifiers: Set<String> = ["序号","代码","表单编号","变量代码","变量名","页码","CODE","FORMOID","SHEETNAME","SHEETNAMEFORMOID","SHEET名称表单编号","VARIABLE","OID","DATASET","DOMAIN"]
        let schema = !keys.isDisjoint(with:descriptors) && keys.intersection(descriptors.union(identifiers)).count >= 2
        if schema && !keys.contains(where: { ListingParser.clinicalAliases[$0] == "SUBJID" }) { return true }
        let forms: Set<String> = ["不良事件","生命体征","合并用药","既往病史","体格检查","实验室检查","随机化","筛选期","观察期","退出研究","知情同意","人口学","DEMOGRAPHICS","VITALSIGNS","ADVERSEEVENTS","CONCOMITANTMEDICATIONS","MEDICALHISTORY","PHYSICALEXAMINATION"]
        var matches = [Int:Set<String>]()
        for row in firstRows.dropFirst() {
            for (i,value) in row.cells where value.utf8.count <= 80 {
                let key = ListingParser.key(value)
                if forms.contains(key) { matches[i,default:[]].insert(key) }
            }
        }
        return matches.values.contains { $0.count >= 3 }
    }
    private func initialize() {
        guard !firstRows.isEmpty else { initialized = true; return }
        func score(_ row: ListingRow) -> Int {
            row.cells.values.reduce(0) { sum,value in
                let oid=ListingParser.extractOID(value) ?? value
                if ListingParser.oidType(oid) != nil { return sum+100 }
                if ListingParser.isCodingReference(value) || ListingParser.metaNames.contains(ListingParser.key(oid)) { return sum+10 }
                return sum+(ListingParser.inferType(value) != nil ? 5:0)
            }
        }
        let best = firstRows.indices.max { score(firstRows[$0]) < score(firstRows[$1]) } ?? 0
        let combinedHeader = firstRows[0].cells.values.compactMap(ListingParser.extractOID).count >= 2
        let clinicalHeader = firstRows[0].cells.values.contains { ListingParser.oidType(ListingParser.extractOID($0) ?? $0) != nil }
        directory = !clinicalHeader && isDirectory()
        let bestRow = directory || combinedHeader ? 0 : (score(firstRows[best]) > 0 ? best : 0)
        func hasTermOID(_ row: ListingRow) -> Bool {
            row.cells.values.contains { ListingParser.oidType($0) != nil }
        }
        func isOIDRow(_ row: ListingRow) -> Bool {
            let values = row.cells.values.filter { !$0.isEmpty }
            if hasTermOID(row) { return true }
            return values.contains { ListingParser.metaNames.contains($0) || ListingParser.isSensitiveHeader($0) }
                && values.allSatisfy { $0.range(of: "^[A-Z][A-Z0-9_]{1,31}$", options: .regularExpression) != nil }
        }
        var end = bestRow
        if !directory, !combinedHeader, !isOIDRow(firstRows[end]), end+1 < firstRows.count, isOIDRow(firstRows[end+1]) { end += 1 }
        var start = end
        if isOIDRow(firstRows[end]) {
            while start > 0 && end-start < 2 {
                let previous = firstRows[start-1]
                guard previous.number+1 == firstRows[start].number,
                      score(previous)>0 || previous.cells.values.contains(where: { ListingParser.isSensitiveHeader($0) || $0.range(of:"[一-鿿]", options:.regularExpression) != nil }) else { break }
                start -= 1
            }
        }
        headerSource = Array(firstRows.prefix(end+1))
        let headers = firstRows[start...end]
        // A metadata-only OID row can inherit privacy flags, but cannot promote a vendor field to a coding target.
        let inferFromLabels = end != bestRow || hasTermOID(firstRows[end])
        let maxColumn = headers.flatMap { $0.cells.keys }.max() ?? 0
        headerRows = headers.map(\.number)
        columns = (0...maxColumn).map { index in
            let labels = headers.compactMap { $0.cells[index] }.filter { !$0.isEmpty }
            let last = firstRows[end].cells[index] ?? ""
            let oid = ListingParser.extractOID(last) ?? (last.range(of:"^[A-Z][A-Z0-9_]{1,31}$",options:.regularExpression) != nil ? last:nil)
            let title = headers.dropLast().compactMap { $0.cells[index] }.filter { !$0.isEmpty }.joined(separator:" / ")
            let name = title.isEmpty ? (labels.first ?? "列\(index + 1)") : title
            let sensitive = labels.contains(where:ListingParser.isSensitiveHeader) || ListingParser.isSensitiveHeader(labels.joined(separator: " / "))
            let referenceOnly = oid.map { ListingParser.isCodingReference($0)
                || $0.range(of:"(AENO|MHNO|YN|INDC)[0-9]*$",options:.regularExpression) != nil || ["CMTERM","MHATRT","SHREAS","MHPADESC"].contains($0) } ?? false
            let fallback = inferFromLabels ? labels.dropLast().reversed().compactMap(ListingParser.inferType).first : nil
            let type = directory || sensitive || referenceOnly ? nil : (ListingParser.inferType(last) ?? fallback)
            let meta = !directory && !sensitive && labels.contains {
                let key = ListingParser.key($0)
                return ListingParser.metaNames.contains(key) ||
                    ((ListingParser.domains.contains(where: key.hasPrefix) || $0.contains(where: { "（([".contains($0) }))
                        && ListingParser.clinicalColumn($0) != nil)
            }
            return ListingColumn(index: index, name: name, oid: oid, isSensitive: sensitive, suggestedCodingType: type, suggestedMetadata: meta)
        }
        privateIndices = Set(columns.filter(\.isSensitive).map(\.index))
        initialized = true
        var dataStart = end + 1
        if dataStart < firstRows.count {
            let cells = firstRows[dataStart].cells.values.filter { !$0.isEmpty }
            let explicit = cells.contains { $0.range(of:"(?i)^(单位|units?)",options:.regularExpression) != nil }
            if (explicit || cells.count >= 2) && cells.allSatisfy({ $0.range(of:"(?i)^(单位|units?)(提示|[:： ].*)?$|^(无单位|-|%|mg|kg|mmHg|mmol/L|mg/L)$",options:.regularExpression) != nil }) {
                headerRows.append(firstRows[dataStart].number); dataStart += 1
            }
        }
        for row in firstRows.dropFirst(dataStart) { store(row) }
        firstRows.removeAll(keepingCapacity: false)
    }
    private func store(_ row: ListingRow) {
        if let last = row.cells.keys.max(), last >= columns.count {
            for index in columns.count...last { columns.append(ListingColumn(index: index, name: "列\(index + 1)", oid: nil, isSensitive: false, suggestedCodingType: nil, suggestedMetadata: false)) }
        }
        // Raw private values are discarded before any persistent in-memory row/provenance structure.
        rows.append(ListingRow(number: row.number, cells: row.cells.filter { !privateIndices.contains($0.key) && $0.key < columns.count }))
    }
    func applyHeaderMerges(_ merges:[(Int,Int,Int,Int)]) {
        if !initialized { initialize() }
        for (startColumn,startRow,endColumn,endRow) in merges where startRow <= (headerRows.max() ?? 0) && endRow <= (headerRows.max() ?? 0) {
            guard let title=headerSource.first(where:{$0.number==startRow})?.cells[startColumn], !title.isEmpty else { continue }
            for index in startColumn...endColumn where columns.indices.contains(index) {
                let old=columns[index]
                let name = old.name == title ? title : title + " / " + old.name
                let sensitive=old.isSensitive || ListingParser.isSensitiveHeader(title) || ListingParser.isSensitiveHeader(name)
                columns[index]=ListingColumn(index:index,name:name,oid:old.oid,isSensitive:sensitive,suggestedCodingType:sensitive ? nil:old.suggestedCodingType,suggestedMetadata:!sensitive && old.suggestedMetadata)
            }
        }
        privateIndices=Set(columns.filter(\.isSensitive).map(\.index))
        rows=rows.map { ListingRow(number:$0.number,cells:$0.cells.filter { !privateIndices.contains($0.key) }) }

        headersVerified=true
    }
    func finish(complete:Bool = true) throws -> ParsedSheet {
        if !initialized { initialize() }
        for i in columns.indices where columns[i].suggestedCodingType != nil {
            let nearby = max(0,i-2)..<min(columns.count,i+3)
            let lab = nearby.contains { j in
                guard i != j else { return false }
                let other = columns[j], key = ListingParser.key(other.oid ?? other.name)
                return other.name.contains("结果") || other.name.contains("单位") ||
                    ["ORRES","RES","ORRESU","UNIT","UNITS","RESULT"].contains(where:key.hasSuffix)
            }
            columns[i].suspectedLabResults = lab
        }
        let populated = Set(columns.compactMap { col -> Int? in
            guard !col.isSensitive, AuditField.parse(col.oid ?? col.name) != nil,
                  rows.contains(where:{ !($0.cells[col.index] ?? "").trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) else { return nil }
            return col.index
        })
        return ParsedSheet(summary: SheetSummary(name: name, columns: columns, headerRows: headerRows, dataRowCount: rows.count,isDirectory:directory,headersVerified:headersVerified,rowCountIsComplete:complete,populatedCodingColumns:populated), rows: rows, headers:headerSource.filter { headerRows.contains($0.number) })
    }
}

// Derived from the original selected metadata in both exchange formats. Keep
// every nonempty source alongside the single value projected for interchange.
struct ClinicalProjection: Sendable {
    var fields = [String:String]()
    var sources = [String:[String]]()
    var concepts = [String:String]()
    var multiple = Set<String>()

    init(_ entries: [(String,String)], domain: String?) {
        var ranks = [String:(Int,String,String)]()
        for (name, value) in entries where !value.isEmpty {
            let oid = ListingParser.key(ListingParser.extractOID(name) ?? name)
            let scoped = ListingParser.domainField(oid)
            if let scoped, let domain, scoped.domain != domain { continue }
            sources[oid, default: []].append(value)
            guard let field = scoped?.field ?? ListingParser.clinicalColumn(name) else { continue }
            concepts[oid] = field
            let rank: Int
            if let scoped {
                rank = ["SPID","STDAT","ENDAT","SER","SEV","REL"].contains(scoped.suffix) ? 4 : 3
            } else {
                rank = oid == ListingParser.key(field) ? 2 : oid == "USUBJID" ? 1 : 0
            }
            // Equal-priority aliases use the OID, never the sheet's column order.
            let candidate = (-rank, oid, value)
            if let previous = ranks[field] {
                multiple.insert(field)
                if candidate >= previous { continue }
            }
            fields[field] = value
            ranks[field] = candidate
        }
    }

    func changes(from old: ClinicalProjection, termOnly: Bool, complete: Bool) -> Set<String> {
        var changed = Set<String>()
        for key in Set(sources.keys).union(old.sources.keys) where sources[key] != old.sources[key] {
            let concept = concepts[key] ?? old.concepts[key]
            if termOnly && concept == "SUBJID" { continue }
            // Native metadata records the whole selection. Older/external
            // CSVs can use a different single alias for the same concept.
            if let concept {
                if !multiple.contains(concept) && !old.multiple.contains(concept) &&
                    (!complete || fields[concept] != old.fields[concept]) { continue }
            } else if !complete { continue }
            changed.insert(key)
        }
        return changed
    }
}

extension ListingOccurrence {
    func projection(for type: CodingType) -> ClinicalProjection {
        ClinicalProjection(metadata.map { ($0.name, $0.value) }, domain: sourceDomain ?? type.rawValue)
    }
    var clinicalFields: [String:String] {
        ClinicalProjection(metadata.map { ($0.name, $0.value) }, domain: sourceDomain).fields
    }
}

public struct SheetFocusGroup: Sendable {
    public var codingCoreSheets: [SheetSummary] { coreSheets.filter { !$0.suggestedColumns.isEmpty } }
    public var auditCoreSheets: [SheetSummary] { coreSheets.filter(\.hasAuditColumns) }
    // Compatibility union for the combined sheet browser only.
    public let coreSheets: [SheetSummary], collapsedSheets: [SheetSummary]
    public let samples: [ColumnReference:[String]]
}

extension ListingDocument {
    private static let sensitiveSample = "(?i)" + [
        #"[A-Z0-9._%+-]{1,64}@[A-Z0-9.-]+\.[A-Z]{2,}"#,
        #"(?<!\d)(?:\d{17}[\dX]|\d{15}|(?:\+?86[- ]?)?1[3-9]\d{9})(?!\d)"#,
        #"(?:受试者(?:编号|号|ID)?|筛选号|(?:U?SUBJ(?:ECT)?|PATIENT)\s*(?:ID|NO)?|SCR(?:EEN)?|PID)[:：#\s_-]*(?:[A-Z]{1,8}[-_]?)?(?:(?:\d{2,}[-_]){1,3}\d{2,}|\d{6,})"#,
        #"[A-Z]{1,8}[-_](?:\d{2,}[-_]){1,3}\d{2,}|[A-Z]{1,8}[-_]?\d{6,}|(?<!\d)\d{3,5}[-_]\d{3,6}(?!\d)"#
    ].joined(separator: "|")

    private static func preview(_ text: String) -> String {
        // Mask before clipping, including identifiers that straddle the preview boundary.
        String(text.replacingOccurrences(of: sensitiveSample, with: "••", options: .regularExpression).prefix(36))
    }

    public var focusGroup: SheetFocusGroup {
        var core = [SheetSummary](), collapsed = [SheetSummary](), samples = [ColumnReference:[String]]()
        for sheet in sheets {
            let columns = sheet.summary.columns.filter {
                !$0.isSensitive && ($0.suggestedCodingType != nil || AuditField.parse($0.oid ?? $0.name) != nil)
            }
            if sheet.summary.isDirectory || columns.isEmpty { collapsed.append(sheet.summary); continue }
            core.append(sheet.summary)
            for column in columns {
                let ref = ColumnReference(sheetName:sheet.summary.name,columnIndex:column.index)
                samples[ref] = sheet.rows.lazy.compactMap { $0.cells[column.index] }.filter { !$0.isEmpty }.prefix(3).map {
                    Self.preview($0)
                }
            }
        }
        return SheetFocusGroup(coreSheets:core,collapsedSheets:collapsed,samples:samples)
    }
}
