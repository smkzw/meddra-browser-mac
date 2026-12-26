import Foundation
import CoreFoundation
import zlib

// Read-only ZIP reader. Central-directory sizes are authoritative for descriptor archives.
// No archive member is ever extracted to disk; XML consumes bounded inflation streams.
struct ZipEntry {
    let name: String
    let method: UInt16
    let flags: UInt16
    let crc: UInt32
    let compressed: Int
    let uncompressed: Int
    let offset: Int
}
struct ListingZIP {
    let data: Data
    let entries: [String: ZipEntry]
    let centralStart: Int
    let budget: InflationBudget
    init(_ data: Data, limits: ImportLimits, verifyAll: Bool = false) throws {
        self.data = data
        self.budget = InflationBudget(limit:verifyAll ? 16 * 1024 * 1024 * 1024 : limits.maxUncompressedBytes)
        func u16(_ p: Int) throws -> UInt16 { try Self.number(data, p, UInt16.self) }
        func u32(_ p: Int) throws -> UInt32 { try Self.number(data, p, UInt32.self) }
        func u64(_ p: Int) throws -> UInt64 { try Self.number(data, p, UInt64.self) }
        guard data.count >= 22 else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        var end: Int?
        for p in stride(from: data.count - 22, through: max(0, data.count - 65_557), by: -1) {
            if try u32(p) == 0x06054b50, p + 22 + Int(try u16(p + 20)) == data.count { end = p; break }
        }
        guard let end, try u16(end + 4) == 0, try u16(end + 6) == 0 else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        var count = UInt64(try u16(end + 10)), directorySize = UInt64(try u32(end + 12)), directoryOffset = UInt64(try u32(end + 16))
        guard try u16(end + 8) == u16(end + 10) else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        var directoryEndLimit = end
        if count == 0xffff || directorySize == 0xffffffff || directoryOffset == 0xffffffff {
            guard end >= 20, try u32(end - 20) == 0x07064b50, try u32(end - 16) == 0, try u32(end - 4) == 1 else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
            let record = try Self.int(u64(end - 12))
            guard try u32(record) == 0x06064b50, try u64(record + 4) >= 44,
                  try u32(record + 16) == 0, try u32(record + 20) == 0,
                  try u64(record + 24) == u64(record + 32) else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
            let recordSize = try Self.int(u64(record + 4))
            guard record <= end - 20 - 12, recordSize <= end - 20 - 12 - record else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
            count = try u64(record + 32); directorySize = try u64(record + 40); directoryOffset = try u64(record + 48)
            directoryEndLimit = record
        }
        let start = try Self.int(directoryOffset), size = try Self.int(directorySize)
        guard count <= 10_000, start <= directoryEndLimit, size <= directoryEndLimit - start else { throw ListingError.limitExceeded("工作簿展开后超过安全上限，请拆分后导入") }
        centralStart = start
        var cursor = start, total = 0, entries = [String: ZipEntry]()
        for _ in 0..<Int(count) {
            guard cursor <= start + size - 46, try u32(cursor) == 0x02014b50 else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
            let flags = try u16(cursor + 8), method = try u16(cursor + 10)
            guard flags & 0x41 == 0, method == 0 || method == 8 else { throw ListingError.unsafeContent("不支持加密或此压缩方式，请另存标准 XLSX") }
            let nameLength = Int(try u16(cursor + 28)), extraLength = Int(try u16(cursor + 30)), commentLength = Int(try u16(cursor + 32))
            let next = cursor + 46 + nameLength + extraLength + commentLength
            guard next <= start + size else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
            let nameData = data.subdata(in: cursor + 46..<cursor + 46 + nameLength)
            let name = try Self.decodeName(nameData, flags: flags)
            try Self.validateName(name)
            let mode = (try u32(cursor + 38) >> 16) & 0xf000
            guard mode != 0xa000 else { throw ListingError.unsafeContent("工作簿包含不安全的文件引用，已停止读取") }
            var uncompressed = UInt64(try u32(cursor + 24)), compressed = UInt64(try u32(cursor + 20)), offset = UInt64(try u32(cursor + 42))
            var disk = UInt64(try u16(cursor + 34)), extra = cursor + 46 + nameLength
            var found64 = false
            while extra < cursor + 46 + nameLength + extraLength {
                guard extra + 4 <= cursor + 46 + nameLength + extraLength else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
                let tag = try u16(extra), length = Int(try u16(extra + 2)), finish = extra + 4 + length
                guard finish <= cursor + 46 + nameLength + extraLength else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
                if tag == 1 {
                    found64 = true
                    var at = extra + 4
                    func next64() throws -> UInt64 { guard at + 8 <= finish else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }; defer { at += 8 }; return try u64(at) }
                    if uncompressed == 0xffffffff { uncompressed = try next64() }
                    if compressed == 0xffffffff { compressed = try next64() }
                    if offset == 0xffffffff { offset = try next64() }
                    if disk == 0xffff { guard at + 4 <= finish else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }; disk = UInt64(try u32(at)) }
                }
                extra = finish
            }
            guard (uncompressed != 0xffffffff && compressed != 0xffffffff && offset != 0xffffffff) || found64, disk == 0 else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
            let unc = try Self.int(uncompressed), comp = try Self.int(compressed), off = try Self.int(offset)
            guard unc <= 16 * 1024 * 1024 * 1024 - total else { throw ListingError.limitExceeded("工作簿展开后超过安全上限，请拆分后导入") }
            total += unc
            guard entries[name] == nil else { throw ListingError.unsafeContent("工作簿包含不安全的文件引用，已停止读取") }
            entries[name] = ZipEntry(name: name, method: method, flags: flags, crc: try u32(cursor + 16), compressed: comp, uncompressed: unc, offset: off)
            cursor = next
        }
        guard cursor == start + size else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        self.entries = entries
    }
    static func number<T: FixedWidthInteger>(_ data: Data, _ offset: Int, _ type: T.Type) throws -> T {
        guard offset >= 0, offset <= data.count - MemoryLayout<T>.size else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        return data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
    }
    static func int(_ value: UInt64) throws -> Int {
        guard value <= UInt64(Int.max) else { throw ListingError.limitExceeded("工作簿展开后超过安全上限，请拆分后导入") }; return Int(value)
    }
    static func decodeName(_ data: Data, flags: UInt16) throws -> String {
        let cp437 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
        guard let name = String(data: data, encoding: .utf8) ?? (flags & 0x800 == 0 ? String(data: data, encoding: cp437) : nil), !name.isEmpty else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        return name
    }
    static func validateName(_ name: String) throws {
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        guard !name.hasPrefix("/"), !name.contains("\\"), !name.contains(":"), !name.contains("\0"),
              !parts.contains(".."), !parts.contains("."), !parts.dropLast().contains("") else { throw ListingError.unsafeContent("工作簿包含不安全的文件引用，已停止读取") }
    }
    func stream(_ name: String, previewRows: Int? = nil) throws -> ZipXMLStream {
        guard let entry = entries[name], !name.hasSuffix("/") else { throw ListingError.invalidFile("工作簿缺少必要内容，请重新导出") }
        let p = entry.offset
        guard try Self.number(data, p, UInt32.self) == 0x04034b50 else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        let flags = try Self.number(data, p + 6, UInt16.self), method = try Self.number(data, p + 8, UInt16.self)
        let nameLength = Int(try Self.number(data, p + 26, UInt16.self)), extraLength = Int(try Self.number(data, p + 28, UInt16.self))
        let start = p + 30 + nameLength + extraLength
        guard flags == entry.flags, method == entry.method, start <= centralStart, entry.compressed <= centralStart - start,
              try Self.decodeName(data.subdata(in: p + 30..<p + 30 + nameLength), flags: flags) == name else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        if method == 0 && entry.compressed != entry.uncompressed { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
        return ZipXMLStream(data: data, start: start, entry: entry, budget:budget, previewRows:previewRows)
    }
}

final class InflationBudget {
    let limit: Int
    var used = 0
    init(limit:Int) { self.limit = limit }
    func consume(_ count:Int) throws {
        guard count <= limit-used else { throw ListingError.limitExceeded("工作簿展开后超过安全上限，请拆分后导入") }
        used += count
    }
}

final class ZipXMLStream: InputStream {
    private let data: Data, start: Int, entry: ZipEntry
    private let budget: InflationBudget
    private let previewRows: Int?
    private var rowMatch = 0, rowsRead = 0
    private let rowEnd = Array("</row>".utf8)
    private var cursor = 0, outputCount = 0, checksum: uLong = 0
    private var inflater = z_stream(), initialized = false, status: Stream.Status = .notOpen
    private var failure: Error?, doctypeMatch = 0, validated = false
    private let doctype = Array("<!DOCTYPE".utf8)
    init(data: Data, start: Int, entry: ZipEntry, budget: InflationBudget, previewRows: Int?) { self.previewRows = previewRows; self.budget = budget; self.data = data; self.start = start; self.entry = entry; super.init(data: Data()) }
    override var streamStatus: Stream.Status { status }
    override var streamError: Error? { failure }
    override var hasBytesAvailable: Bool { status == .open }
    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>, length len: UnsafeMutablePointer<Int>) -> Bool { false }
    override func open() {
        guard status == .notOpen else { return }
        status = .open
        if entry.method == 8 {
            let result = inflateInit2_(&inflater, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
            if result != Z_OK { fail(ListingError.invalidFile("工作簿不完整或损坏，请重新导出")) } else { initialized = true }
        }
    }
    override func close() { if initialized { inflateEnd(&inflater); initialized = false }; if status != .error { status = .closed } }
    deinit { if initialized { inflateEnd(&inflater) } }
    private func fail(_ error: Error) { failure = error; status = .error }
    private func validate(_ buffer: UnsafeMutablePointer<UInt8>, _ count: Int, complete: Bool) throws {
        guard count <= entry.uncompressed - outputCount else { throw ListingError.limitExceeded("工作簿展开后超过安全上限，请拆分后导入") }
        try budget.consume(count)
        outputCount += count
        checksum = crc32(checksum, buffer, uInt(count))
        for i in 0..<count {
            let byte = buffer[i]
            if byte == 0 { continue } // Also detects UTF-16/UTF-32 declarations.
            let upper = (97...122).contains(byte) ? byte - 32 : byte
            if upper == doctype[doctypeMatch] { doctypeMatch += 1 } else { doctypeMatch = upper == 60 ? 1 : 0 }
            if doctypeMatch == doctype.count { throw ListingError.unsafeContent("工作簿包含不安全的文件引用，已停止读取") }
        }
        if complete {
            guard outputCount == entry.uncompressed, cursor == entry.compressed, UInt32(checksum) == entry.crc else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
            validated = true; status = .atEnd
        }
    }
    private func visible(_ buffer: UnsafeMutablePointer<UInt8>, _ count: Int) -> Int {
        guard let previewRows else { return count }
        for i in 0..<count {
            let byte=buffer[i]
            if byte == rowEnd[rowMatch] { rowMatch += 1 } else { rowMatch = byte == 60 ? 1:0 }
            if rowMatch == rowEnd.count {
                rowMatch=0;rowsRead += 1
                if rowsRead >= previewRows { status = .atEnd;return i+1 }
            }
        }
        return count
    }
    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        if status == .notOpen { open() }
        if status == .error { return -1 }; if status != .open || len == 0 { return 0 }
        do {
            try Task.checkCancellation()
            if entry.method == 0 {
                let amount = min(previewRows == nil ? len:min(len,8192), entry.compressed - cursor)
                data.copyBytes(to: buffer, from: start + cursor..<start + cursor + amount); cursor += amount
                try validate(buffer, amount, complete: cursor == entry.compressed); return visible(buffer,amount)
            }
            while true {
                let available = min(entry.compressed - cursor, Int(UInt32.max)), capacity = min(previewRows == nil ? len:min(len,8192), Int(UInt32.max))
                var produced = 0
                let result: Int32 = data.withUnsafeBytes { raw in
                    inflater.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: UInt8.self).baseAddress!.advanced(by: start + cursor))
                    inflater.avail_in = uInt(available); inflater.next_out = buffer; inflater.avail_out = uInt(capacity)
                    let result = inflate(&inflater, Z_NO_FLUSH)
                    cursor += available - Int(inflater.avail_in); produced = capacity - Int(inflater.avail_out)
                    inflater.next_in = nil; inflater.next_out = nil
                    return result
                }
                guard result == Z_OK || result == Z_STREAM_END else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
                try validate(buffer, produced, complete: result == Z_STREAM_END)
                if produced > 0 || result == Z_STREAM_END { return visible(buffer,produced) }
                guard available > 0 else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
            }
        } catch { fail(error); return -1 }
    }
    func finishValidation() throws {
        if let failure { throw failure }
        var buffer = [UInt8](repeating: 0, count: 8192)
        while status == .open { if read(&buffer, maxLength: buffer.count) < 0 { throw failure! } }
        if let failure { throw failure }
        guard validated else { throw ListingError.invalidFile("工作簿不完整或损坏，请重新导出") }
    }
}

private class SpreadsheetXML: NSObject, XMLParserDelegate {
    var failure: Error?
    var previewComplete = false
    func reject(_ parser: XMLParser, _ message: String) { failure = ListingError.invalidFile(message); parser.abortParsing() }
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) { failure = ListingError.unsafeContent("XML 不允许实体声明"); parser.abortParsing() }
    func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) { failure = ListingError.unsafeContent("XML 不允许外部实体"); parser.abortParsing() }
    func parser(_ parser: XMLParser, resolveExternalEntityName name: String, systemID: String?) -> Data? { failure = ListingError.unsafeContent("XML 不允许解析外部实体"); parser.abortParsing(); return nil }
    static func local(_ name: String) -> String { String(name.split(separator: ":").last ?? "") }
    static func attribute(_ attributes: [String: String], _ name: String) -> String? { attributes[name] ?? attributes.first { local($0.key) == name }?.value }
    func run(_ stream: ZipXMLStream) throws {
        stream.open(); defer { stream.close() }
        let parser = XMLParser(stream: stream); parser.delegate = self; parser.shouldResolveExternalEntities = false
        let succeeded = parser.parse()
        if let error = stream.streamError { throw error }; if let failure { throw failure }
        if previewComplete { return }
        guard succeeded else { throw ListingError.invalidFile("工作簿结构异常，请重新导出") }
        try stream.finishValidation()
    }
}
private final class RelationshipXML: SpreadsheetXML {
    var relationships = [String: (target: String, type: String, external: Bool)]()
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        guard Self.local(elementName) == "Relationship" else { return }
        guard let id = attributes["Id"], let target = attributes["Target"], let type = attributes["Type"], relationships[id] == nil else { reject(parser, "工作簿关系缺失字段或 ID 重复"); return }
        relationships[id] = (target, type, attributes["TargetMode"]?.lowercased() == "external")
    }
}
private final class WorkbookXML: SpreadsheetXML {
    var sheets = [(String, String)]()
    var date1904 = false
    let limit: Int
    init(limit: Int) { self.limit = limit }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        if Self.local(elementName) == "workbookPr" { date1904 = ["1","true"].contains(attributes["date1904"] ?? "") }
        guard Self.local(elementName) == "sheet" else { return }
        guard let name = attributes["name"], let id = Self.attribute(attributes, "id"), !name.isEmpty,
              !sheets.contains(where: { $0.0 == name || $0.1 == id }), sheets.count < limit else { reject(parser, "工作表超过 \(limit) 个或存在重复/无效名称"); return }
        sheets.append((name, id))
    }
}
private final class StylesXML: SpreadsheetXML {
    var formats = [Int:String](), dateStyles = Set<Int>(), inCellFormats = false, index = 0
    func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]) {
        switch Self.local(elementName) {
        case "numFmt": if let id=Int(attributes["numFmtId"] ?? ""), let code=attributes["formatCode"] { formats[id]=code }
        case "cellXfs": inCellFormats=true;index=0
        case "xf" where inCellFormats:
            let id=Int(attributes["numFmtId"] ?? "") ?? 0
            let code=(formats[id] ?? "").replacingOccurrences(of:"\"[^\"]*\"|\\\\.",with:"",options:.regularExpression).lowercased()
            if (14...22).contains(id) || (45...47).contains(id) || code.contains("yy") || code.contains("dd") { dateStyles.insert(index) }
            index += 1
        default:break
        }
    }
    func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) { if Self.local(elementName) == "cellXfs" { inCellFormats=false } }
}
private final class StringReferencesXML: SpreadsheetXML {
    let preview:Bool, columns:Set<Int>?, headersOnly:Bool
    var wanted=Set<Int>(), row=0, column=0, shared=false, capture=false, text=""
    init(preview:Bool,columns:Set<Int>?,headersOnly:Bool) { self.preview=preview;self.columns=columns;self.headersOnly=headersOnly }
    func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]) {
        switch Self.local(elementName) {
        case "row":
            guard row < 200_000 else { reject(parser,"工作表行号超出范围"); return }
            row=Int(attributes["r"] ?? "") ?? row+1; column = -1
        case "c":
            column += 1
            if let r=attributes["r"] {
                let letters=r.prefix { $0.isASCII && $0.isLetter }
                guard !letters.isEmpty, letters.count<=3 else { reject(parser,"单元格坐标无效"); return }
                column=letters.uppercased().utf8.reduce(0) { $0*26+Int($1)-64 }-1
            }
            shared=attributes["t"]=="s" && (row<=32 || (!headersOnly && (columns?.contains(column) ?? true)));text=""
        case "v":capture=true
        default:break
        }
    }
    func parser(_ parser:XMLParser,foundCharacters string:String) { if shared && capture { text += string;if text.count>32 { reject(parser,"共享字符串索引无效") } } }
    func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) {
        switch Self.local(elementName) {
        case "v":capture=false
        case "c":if shared,let id=Int(text) { wanted.insert(id) };shared=false
        case "row":if preview && row>=32 { previewComplete=true;parser.abortParsing() }
        default:break
        }
    }
}
private struct SharedStringTable {
    var bytes = Data(), offsets = [Int:Range<Int>]()
    var count=0
    mutating func append(_ value:String,retain:Bool) {
        if retain { let start=bytes.count;bytes.append(contentsOf:value.utf8);offsets[count]=start..<bytes.count }
        count += 1
    }
    func contains(_ index:Int)->Bool { offsets[index] != nil }
    subscript(_ index:Int)->String { String(decoding:bytes[offsets[index]!],as:UTF8.self) }
}
private final class SharedStringsXML: SpreadsheetXML {
    let wanted:Set<Int>
    init(wanted:Set<Int>) { self.wanted=wanted }
    var strings=SharedStringTable(),text="",active=false,inText=false,phonetic=false
    func parser(_ parser:XMLParser,didStartElement elementName:String,namespaceURI:String?,qualifiedName:String?,attributes:[String:String]) {
        switch Self.local(elementName) { case "si":active=wanted.contains(strings.count);text="";case "rPh":phonetic=true;case "t":inText=true;default:break }
    }
    func parser(_ parser:XMLParser,foundCharacters string:String) {
        if active && inText && !phonetic { text += string;if text.utf8.count>1_048_576 { reject(parser,"共享字符串超过 1 MB") } }
    }
    func parser(_ parser:XMLParser,didEndElement elementName:String,namespaceURI:String?,qualifiedName:String?) {
        switch Self.local(elementName) {
        case "si":if strings.count>=1_000_000 { reject(parser,"共享字符串数量超过安全上限") } else { strings.append(text,retain:active) };text="";active=false
        case "rPh":phonetic=false
        case "t":inText=false
        default:break
        }
    }
}
private final class WorksheetXML: SpreadsheetXML {
    let shared: SharedStringTable, collector: SheetCollector
    let dateStyles:Set<Int>, date1904:Bool
    var styleIndex = 0
    var codingColumns = Set<Int>()
    var formula=false, hasCache=false, reference=""
    let headersOnly:Bool
    var merges = [(Int,Int,Int,Int)]()
    let preview: Bool
    let projection: Set<Int>?
    var row = 0, column = 0, nextColumn = 0, inRow = false, inCell = false, value = "", cellType = "", capture = false, phonetic = false
    var cells = [Int: String](), seen = Set<Int>()
    init(shared: SharedStringTable, collector: SheetCollector, preview: Bool, projection: Set<Int>?, dateStyles:Set<Int>, date1904:Bool, headersOnly:Bool) { self.headersOnly=headersOnly; self.dateStyles=dateStyles;self.date1904=date1904; self.shared = shared; self.collector = collector; self.preview = preview; self.projection = projection }
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        let name = Self.local(elementName)
        if name == "mergeCell", let reference=attributes["ref"] {
            let pieces=reference.split(separator:":").map(String.init)
            func coordinate(_ text:String)->(Int,Int)? {
                let letters=text.prefix { $0.isASCII && $0.isLetter }
                guard !letters.isEmpty,letters.count<=3,let row=Int(text.dropFirst(letters.count)),row>0 else { return nil }
                let col=letters.uppercased().utf8.reduce(0) { $0*26+Int($1)-64 }-1
                return col<16384 ? (col,row):nil
            }
            guard pieces.count==2,let a=coordinate(pieces[0]),let b=coordinate(pieces[1]),a.0<=b.0,a.1<=b.1 else { reject(parser,"合并单元格范围无效");return }
            if a.1<=32 && b.1<=32 { merges.append((a.0,a.1,b.0,b.1)) }
        } else if name == "row" {
            guard !inRow else { reject(parser, "工作表 row 嵌套无效"); return }
            if let r = attributes["r"] { guard let number = Int(r), number > row else { reject(parser, "工作表行号重复或无效"); return }; row = number } else { row += 1 }
            inRow = true; cells = [:]; seen = []; nextColumn = 0
            if row > collector.limits.maxRowsPerSheet { reject(parser, "工作表行数超过 200,000 或指定上限") }
        } else if name == "c" {
            guard inRow && !inCell else { reject(parser, "单元格不在有效行内"); return }
            column = nextColumn
            if let reference = attributes["r"] {
                let letters = reference.prefix { $0.isASCII && $0.isLetter }
                guard !letters.isEmpty, letters.count <= 3, let number = Int(reference.dropFirst(letters.count)), number == row else { reject(parser, "单元格坐标无效"); return }
                var result = 0
                for byte in letters.uppercased().utf8 { result = result * 26 + Int(byte - 64) }
                column = result - 1
            }
            guard column >= 0 && column < 16_384, seen.insert(column).inserted else { reject(parser, "单元格列号超出范围或重复"); return }
            formula=false; hasCache=false; reference=attributes["r"] ?? "第\(row)行第\(column+1)列"
            styleIndex = Int(attributes["s"] ?? "") ?? 0
            nextColumn = column + 1; value = ""; cellType = attributes["t"] ?? "n"; inCell = true
        } else if name == "rPh" { phonetic = true }
        else if name == "f" { formula = true }
        else if name == "v" || name == "t" { capture = true; if name == "v" { hasCache=true } }
    }
    private static let dateFormatter: ISO8601DateFormatter = { let f=ISO8601DateFormatter(); f.formatOptions=[.withInternetDateTime];return f }()
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inCell && capture && !phonetic { value += string; if value.utf8.count > 1_048_576 { reject(parser, "单元格内容超过 1 MB") } }
    }
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        switch Self.local(elementName) {
        case "v", "t": capture = false
        case "rPh": phonetic = false
        case "c":
            if row>32 && (headersOnly || projection.map { !$0.contains(column) } == true) { inCell=false;value="";return }
            if formula && (!hasCache || value.isEmpty) {
                if codingColumns.contains(column) {
                    reject(parser,"工作表「\(collector.name)」\(reference) 的公式缺少缓存结果，请先在 Excel 中重新计算并保存后再导入。")
                    return
                }
                cells[column] = ""
            } else if cellType == "s" {
                guard let index = Int(value.trimmingCharacters(in: .whitespacesAndNewlines)), shared.contains(index) else { reject(parser, "部分单元格文字无法读取"); return }; cells[column] = shared[index]
            } else if cellType == "b" {
                guard value == "0" || value == "1" else { reject(parser, "是非值无效"); return }; cells[column] = value == "1" ? "TRUE" : "FALSE"
            } else if cellType == "e" { cells[column] = "[ExcelError] " + value }
            else if cellType == "n", dateStyles.contains(styleIndex), let serial=Double(value), serial.isFinite, abs(serial)<3_000_000 {
                if !date1904 && serial >= 60 && serial < 61 { cells[column] = "1900-02-29" }
                else {
                    let base = date1904 ? -2_082_844_800.0 : -2_209_161_600.0
                    let adjusted = !date1904 && serial < 60 ? serial+1 : serial
                    cells[column] = Self.dateFormatter.string(from:Date(timeIntervalSince1970:base+adjusted*86400))
                }
            } else { cells[column] = value }
            if row > 32, let projection, !projection.contains(column) { cells.removeValue(forKey:column) }
            inCell = false; value = ""
        case "row":
            do { if !headersOnly || row<=32 { try collector.consume(ListingRow(number: row, cells: cells)) } }
            catch { failure = error; parser.abortParsing() }
            cells = [:]; inRow = false
            if preview && row >= 32 { previewComplete = true; parser.abortParsing() }
        default: break
        }
    }
}

public enum XLSXParser {
    public static func parse(data: Data, filename: String = "Listing.xlsx", limits: ImportLimits = ImportLimits()) throws -> ListingDocument {
        try ListingParser.parse(data: data, filename: filename, limits: limits)
    }
    static func resolved(_ target: String, relativeTo part: String) throws -> String {
        guard let decoded = target.removingPercentEncoding, !decoded.contains("\\"), !decoded.contains(":"), !decoded.contains("\0") else { throw ListingError.unsafeContent("工作簿关系含外部地址或非法路径") }
        var stack = decoded.hasPrefix("/") ? [] : part.split(separator: "/").dropLast().map(String.init)
        for component in decoded.split(separator: "/") {
            if component == "." { continue }
            if component == ".." { guard !stack.isEmpty else { throw ListingError.unsafeContent("工作簿包含不安全的文件引用，已停止读取") }; stack.removeLast() }
            else { stack.append(String(component)) }
        }
        let name = stack.joined(separator: "/"); try ListingZIP.validateName(name); return name
    }
    static func read(_ data: Data, limits: ImportLimits, projection: [String:Set<Int>]? = nil, headersOnly:Bool = false, codingColumns:[String:Set<Int>] = [:]) throws -> [ParsedSheet] {
        let zip = try ListingZIP(data, limits: limits)
        var workbook = "xl/workbook.xml"
        if zip.entries["_rels/.rels"] != nil {
            let root = RelationshipXML(); try root.run(zip.stream("_rels/.rels"))
            let candidates = root.relationships.values.filter { $0.type.hasSuffix("/officeDocument") }
            guard candidates.count == 1, let office = candidates.first, !office.external else { throw ListingError.unsafeContent("工作簿主关系无效或指向外部") }
            workbook = try resolved(office.target, relativeTo: "package.xml")
        }
        let book = WorkbookXML(limit: limits.maxSheets); try book.run(zip.stream(workbook))
        let path = workbook.split(separator: "/").dropLast().joined(separator: "/")
        let relationshipsPath = (path.isEmpty ? "" : path + "/") + "_rels/" + (workbook as NSString).lastPathComponent + ".rels"
        let rels = RelationshipXML(); try rels.run(zip.stream(relationshipsPath))
        let styles = StylesXML()
        if let relation=rels.relationships.values.first(where:{$0.type.hasSuffix("/styles")}) {
            guard !relation.external else { throw ListingError.unsafeContent("样式不能来自外部地址") }
            try styles.run(zip.stream(resolved(relation.target,relativeTo:workbook)))
        }
        var wanted=Set<Int>(), referenceParts=Set<String>()
        for (name,id) in book.sheets {
            guard let relation=rels.relationships[id],!relation.external,relation.type.hasSuffix("/worksheet") else { throw ListingError.unsafeContent("工作表关系无效") }
            let part=try resolved(relation.target,relativeTo:workbook)
            guard referenceParts.insert(part).inserted else { throw ListingError.unsafeContent("重复工作表关系") }
            if let projection,projection[name]==nil { continue }
            let refs=StringReferencesXML(preview:projection==nil,columns:codingColumns[name] == nil ? projection?[name] : nil,headersOnly:headersOnly)
            try refs.run(zip.stream(part,previewRows:projection==nil ? 32:nil))
            wanted.formUnion(refs.wanted)
        }
        var strings = SharedStringTable()
        let stringRels = rels.relationships.values.filter { $0.type.hasSuffix("/sharedStrings") }
        guard stringRels.count <= 1 else { throw ListingError.invalidFile("共享字符串关系重复") }
        if let relation = stringRels.first {
            guard !relation.external else { throw ListingError.unsafeContent("共享字符串不能来自外部地址") }
            let parser = SharedStringsXML(wanted:wanted); try parser.run(zip.stream(resolved(relation.target, relativeTo: workbook))); strings = parser.strings
        } else if zip.entries[path + "/sharedStrings.xml"] != nil {
            let parser = SharedStringsXML(wanted:wanted); try parser.run(zip.stream(path + "/sharedStrings.xml")); strings = parser.strings
        }
        var result = [ParsedSheet](), visitedParts = Set<String>()
        for (name, id) in book.sheets {
            try Task.checkCancellation()
            guard let relation = rels.relationships[id], relation.type.hasSuffix("/worksheet"), !relation.external else { throw ListingError.unsafeContent("工作表关系缺失、类型错误或指向外部") }
            let part = try resolved(relation.target, relativeTo: workbook)
            guard visitedParts.insert(part).inserted else { throw ListingError.unsafeContent("工作簿包含不安全的文件引用，已停止读取") }
            if let projection, projection[name] == nil { continue }
            let collector = SheetCollector(name: name, limits: limits)
            let parser = WorksheetXML(shared: strings, collector: collector, preview:projection == nil, projection:codingColumns[name] == nil ? projection?[name] : nil,dateStyles:styles.dateStyles,date1904:book.date1904,headersOnly:headersOnly)
            parser.codingColumns = codingColumns[name] ?? []
            try parser.run(zip.stream(part,previewRows:projection == nil ? 32:nil))
            if projection != nil { collector.applyHeaderMerges(parser.merges) }
            var sheet = try collector.finish(complete:projection != nil && !headersOnly)
            sheet.part = part
            result.append(sheet)
        }
        guard !result.isEmpty || projection != nil else { throw ListingError.invalidFile("工作簿没有可读取的工作表") }
        return result
    }
}
