import Foundation
import CoreFoundation
import CryptoKit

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
    public init(maxUncompressedBytes: Int = 512 * 1024 * 1024, maxSheets: Int = 40,
                maxRowsPerSheet: Int = 200_000, maxUniqueTerms: Int = 20_000, maxOccurrences: Int = 100_000) {
        self.maxUncompressedBytes = min(max(1, maxUncompressedBytes), 512 * 1024 * 1024)
        self.maxSheets = min(max(1, maxSheets), 40)
        self.maxRowsPerSheet = min(max(1, maxRowsPerSheet), 200_000)
        self.maxUniqueTerms = min(max(1, maxUniqueTerms), 20_000)
        self.maxOccurrences = min(max(1, maxOccurrences), 100_000)
    }
}
public enum CodingType: String, Codable, CaseIterable, Sendable {
    case ae = "AE", mh = "MH", cm = "CM", ah = "AH", alr = "ALR", ds = "DS", procedure = "PROCEDURE", other = "OTHER"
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
public struct ListingColumn: Sendable {
    public let index: Int
    public let name: String
    public let oid: String?
    public let isSensitive: Bool
    public let suggestedCodingType: CodingType?
    public let suggestedMetadata: Bool
    public var displayName: String { oid.map { name == $0 ? name : "\(name) (\($0))" } ?? name }
}
public struct SheetSummary: Sendable {
    public let name: String
    public let columns: [ListingColumn]
    public let headerRows: [Int]
    public let dataRowCount: Int
}
struct ListingRow: Sendable { let number: Int; let cells: [Int: String] }
struct ParsedSheet: Sendable { let summary: SheetSummary; let rows: [ListingRow] }
public struct ListingDocument: Sendable {
    public let sourceFilename: String
    let sheets: [ParsedSheet]
    let limits: ImportLimits
    public var summaries: [SheetSummary] { sheets.map(\.summary) }
    public var suggestedColumns: [ColumnOverride] {
        sheets.flatMap { sheet in sheet.summary.columns.compactMap { column in
            column.suggestedCodingType.map { ColumnOverride(sheetName: sheet.summary.name, columnIndex: column.index, codingType: $0) }
        } }
    }
    public var suggestedMetaColumns: [ColumnReference] {
        sheets.flatMap { sheet in sheet.summary.columns.filter(\.suggestedMetadata).map { ColumnReference(sheetName: sheet.summary.name, columnIndex: $0.index) } }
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
    public var occurrenceCount: Int { terms.reduce(0) { $0 + $1.occurrences.count } }
}

public enum ListingParser {
    static func key(_ s: String) -> String {
        s.precomposedStringWithCompatibilityMapping.uppercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }
    static let oidTypes: [String: CodingType] = ["AETERM": .ae, "MHTERM": .mh, "CMTERM": .cm, "AHTERM": .ah, "ALRTERM": .alr, "DSTERM": .ds, "PRTERM": .procedure]
    static let metaNames: Set<String> = ["项目编号", "中心编号", "表单编号", "受试者编号", "筛选号", "访视", "行号", "STUDYID", "SITEID", "USUBJID", "SUBJID", "VISIT", "VISITNUM", "FORM", "FOLDER", "AESPID", "MHSPID", "AESTDAT", "MHSTDAT"]
    public static func isSensitiveHeader(_ name: String) -> Bool {
        let k = key(name)
        let safeNames: Set<String> = ["AENAME", "ADVERSEEVENTNAME", "DISEASENAME", "PROCEDURENAME", "TERMNAME"]
        let personKey = safeNames.reduce(k) { $0.replacingOccurrences(of: $1, with: "") }
        if personKey.contains("NAME") || k.contains("INITIALS") { return true }
        return ["姓名", "身份证", "证件号", "手机号", "电话", "住址", "地址", "邮箱", "电子邮件", "患者名", "病人名", "IDCARD", "NATIONALID", "PASSPORT", "PHONE", "MOBILE", "ADDRESS", "EMAIL"].contains { k.contains($0) }
    }
    static func inferType(_ name: String) -> CodingType? {
        let k = key(name)
        if let type = oidTypes[k] { return type }
        let chinese: [String: CodingType] = ["不良事件名称": .ae, "不良事件": .ae, "AE名称": .ae, "AENAME": .ae, "ADVERSEEVENTNAME": .ae,
            "既往病史": .mh, "疾病名称": .mh, "伴随疾病": .mh, "病史": .mh, "过敏史": .alr,
            "手术操作名称": .procedure, "操作名称": .procedure, "手术名称": .procedure, "伴随用药": .cm]
        return chinese[k]
    }
    public static func parse(url: URL, limits: ImportLimits = ImportLimits()) throws -> ListingDocument {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= limits.maxUncompressedBytes else { throw ListingError.limitExceeded("文件超过 512 MB 或指定导入上限") }
        return try parse(data: Data(contentsOf: url, options: .mappedIfSafe), filename: url.lastPathComponent, limits: limits)
    }
    public static func parse(data: Data, filename: String, limits: ImportLimits = ImportLimits()) throws -> ListingDocument {
        guard data.count <= limits.maxUncompressedBytes else { throw ListingError.limitExceeded("文件超过导入上限") }
        let ext = (filename as NSString).pathExtension.lowercased()
        let sheets: [ParsedSheet]
        switch ext {
        case "xlsx", "xlsm": sheets = try XLSXParser.read(data, limits: limits)
        case "csv", "tsv", "txt":
            let collector = SheetCollector(name: "Sheet1", limits: limits)
            try readDelimited(data, delimiter: ext == "tsv" ? "\t" : nil, limits: limits) { try collector.consume($0) }
            sheets = [try collector.finish()]
        default: throw ListingError.invalidFile("仅支持 XLSX、XLSM、CSV 或 TSV 文件")
        }
        return ListingDocument(sourceFilename: (filename as NSString).lastPathComponent, sheets: sheets, limits: limits)
    }
    public static func extract(_ document: ListingDocument, columnOverrides: [ColumnOverride]? = nil,
                               selectedMetaColumns: [ColumnReference]? = nil) throws -> ListingExtraction {
        let targets = columnOverrides ?? document.suggestedColumns
        let metas = selectedMetaColumns ?? document.suggestedMetaColumns
        let allColumns = Dictionary(uniqueKeysWithValues: document.sheets.flatMap { s in s.summary.columns.map { (ColumnReference(sheetName: s.summary.name, columnIndex: $0.index), $0) } })
        guard Set(targets.map(\.reference)).count == targets.count, Set(metas).count == metas.count else { throw ListingError.invalidColumn("列映射存在重复项") }
        for ref in targets.map(\.reference) + metas {
            guard let column = allColumns[ref] else { throw ListingError.invalidColumn("所选 Sheet 或列不存在") }
            guard !column.isSensitive else { throw ListingError.unsafeContent("姓名、身份证、电话等隐私列不能用于编码或溯源") }
        }
        var order = [String](), raws = [String: (String, CodingType)](), occurrences = [String: [ListingOccurrence]](), count = 0
        for sheet in document.sheets {
            let selected = targets.filter { $0.sheetName == sheet.summary.name }
            let metadata = metas.filter { $0.sheetName == sheet.summary.name }
            for row in sheet.rows {
                try Task.checkCancellation()
                for target in selected {
                    let raw = row.cells[target.columnIndex] ?? ""
                    if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { continue }
                    let id = ListingTerm.key(raw, target.codingType)
                    if raws[id] == nil {
                        guard order.count < document.limits.maxUniqueTerms else { throw ListingError.limitExceeded("唯一待编码术语超过 20,000 条或指定上限") }
                        order.append(id); raws[id] = (raw, target.codingType)
                    }
                    count += 1
                    guard count <= document.limits.maxOccurrences else { throw ListingError.limitExceeded("待编码术语出现次数超过 100,000 次或指定上限") }
                    let values = metadata.map { MetadataValue(column: $0, name: allColumns[$0]!.displayName, value: row.cells[$0.columnIndex] ?? "") }
                    occurrences[id, default: []].append(ListingOccurrence(sheet: sheet.summary.name, column: target.columnIndex, row: row.number, metadata: values))
                }
            }
        }
        let terms = order.map { ListingTerm(id: $0, rawTerm: raws[$0]!.0, codingType: raws[$0]!.1, occurrences: occurrences[$0]!) }
        return ListingExtraction(sourceFilename: document.sourceFilename, columnOverrides: targets, selectedMetaColumns: metas, terms: terms)
    }
    // Validate UTF-8 without materializing the entire decoded file. GB18030 also keeps
    // CSV punctuation outside multibyte sequences, so tokenization can operate on bytes.
    private static func isUTF8(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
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
        try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            let gb = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
            let encoding: String.Encoding = isUTF8(bytes) ? .utf8 : gb
            var i = data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0
            var delimiter: UInt8 = explicit == "\t" ? 9 : 44
            if explicit == nil {
                var j = i, tab = false, comma = false
                while j < bytes.count && bytes[j] != 10 && bytes[j] != 13 {
                    tab = tab || bytes[j] == 9; comma = comma || bytes[j] == 44; j += 1
                }
                if tab && !comma { delimiter = 9 }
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
                guard record <= limits.maxRowsPerSheet else { throw ListingError.limitExceeded("单 Sheet 超过 200,000 行或指定上限") }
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
                    guard !closedQuote else { throw ListingError.invalidFile("CSV 引号结束后存在非法字符") }
                    try append(byte)
                }
            }
            guard !quoted else { throw ListingError.invalidFile("CSV 引号未闭合") }
            if sawAny || !cell.isEmpty || !cells.isEmpty { try endRow() }
        }
    }
}

final class SheetCollector {
    let name: String
    let limits: ImportLimits
    private var firstRows = [ListingRow](), columns = [ListingColumn](), headerRows = [Int](), rows = [ListingRow]()
    private var initialized = false, lastRow = 0
    private var privateIndices = Set<Int>()
    init(name: String, limits: ImportLimits) { self.name = name; self.limits = limits }
    func consume(_ row: ListingRow) throws {
        guard row.number > lastRow, row.number <= limits.maxRowsPerSheet else { throw ListingError.limitExceeded("工作表行号无效、重复或超过上限") }
        lastRow = row.number
        if !initialized {
            if row.cells.values.allSatisfy({ $0.isEmpty }) { return }
            firstRows.append(row)
            if firstRows.count == 2 { initialize() }
        } else { store(row) }
    }
    private func initialize() {
        guard let first = firstRows.first else { initialized = true; return }
        let second = firstRows.count > 1 ? firstRows[1] : nil
        let oidValues = second?.cells.values.filter { !$0.isEmpty } ?? []
        let recognized = oidValues.filter { ListingParser.oidTypes[ListingParser.key($0)] != nil }
        let doubleHeader = !recognized.isEmpty && oidValues.allSatisfy { $0.range(of: "^[A-Z][A-Z0-9_]{1,31}$", options: .regularExpression) != nil }
        let maxColumn = max(first.cells.keys.max() ?? 0, doubleHeader ? second?.cells.keys.max() ?? 0 : 0)
        headerRows = [first.number] + (doubleHeader ? [second!.number] : [])
        columns = (0...maxColumn).map { index in
            let name = first.cells[index].flatMap { $0.isEmpty ? nil : $0 } ?? "列\(index + 1)"
            let oid = doubleHeader ? second?.cells[index] : nil
            let sensitive = ListingParser.isSensitiveHeader(name) || oid.map(ListingParser.isSensitiveHeader) == true
            let type = sensitive ? nil : (oid.flatMap(ListingParser.inferType) ?? ListingParser.inferType(name))
            let meta = !sensitive && (ListingParser.metaNames.contains(ListingParser.key(name)) || oid.map { ListingParser.metaNames.contains(ListingParser.key($0)) } == true)
            return ListingColumn(index: index, name: name, oid: oid, isSensitive: sensitive, suggestedCodingType: type, suggestedMetadata: meta)
        }
        privateIndices = Set(columns.filter(\.isSensitive).map(\.index))
        initialized = true
        if !doubleHeader, let second { store(second) }
        firstRows.removeAll(keepingCapacity: false)
    }
    private func store(_ row: ListingRow) {
        if let last = row.cells.keys.max(), last >= columns.count {
            for index in columns.count...last { columns.append(ListingColumn(index: index, name: "列\(index + 1)", oid: nil, isSensitive: false, suggestedCodingType: nil, suggestedMetadata: false)) }
        }
        // Raw private values are discarded before any persistent in-memory row/provenance structure.
        rows.append(ListingRow(number: row.number, cells: row.cells.filter { !privateIndices.contains($0.key) && $0.key < columns.count }))
    }
    func finish() throws -> ParsedSheet {
        if !initialized { initialize() }
        return ParsedSheet(summary: SheetSummary(name: name, columns: columns, headerRows: headerRows, dataRowCount: rows.count), rows: rows)
    }
}
