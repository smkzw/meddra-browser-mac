import Foundation
import zlib

// Standard OPC workbook/ZIP fixtures, generated locally without a vendor library.
enum XLSXFixture {
    static func put<T: FixedWidthInteger>(_ n: T, _ data: inout Data) { var value = n.littleEndian; withUnsafeBytes(of: &value) { data.append(contentsOf: $0) } }
    static func rawDeflate(_ data: Data) throws -> Data {
        var stream = z_stream()
        precondition(deflateInit2_(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -MAX_WBITS, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK)
        defer { deflateEnd(&stream) }
        var output = [UInt8](repeating: 0, count: Int(compressBound(uLong(data.count))) + 64)
        let result = data.withUnsafeBytes { bytes in output.withUnsafeMutableBufferPointer { target in
            stream.next_in = UnsafeMutablePointer(mutating: bytes.bindMemory(to: UInt8.self).baseAddress); stream.avail_in = uInt(data.count)
            stream.next_out = target.baseAddress; stream.avail_out = uInt(target.count)
            return deflate(&stream, Z_FINISH)
        } }
        precondition(result == Z_STREAM_END)
        return Data(output.prefix(Int(stream.total_out)))
    }
    static func zip(_ files: [(String, Data)], deflated: Bool = false, descriptor: Bool = false, zip64: Bool = false, badCRC: Bool = false) throws -> Data {
        var data = Data(), central = Data()
        for (name, raw) in files {
            let bytes = Data(name.utf8), compressed = deflated ? try rawDeflate(raw) : raw, offset = UInt64(data.count)
            let checksum = raw.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(raw.count))) } ^ (badCRC ? 1 : 0)
            let flags: UInt16 = 0x800 | (descriptor ? 8 : 0), method: UInt16 = deflated ? 8 : 0
            var extra = Data()
            if zip64 { put(UInt16(1), &extra); put(UInt16(16), &extra); put(UInt64(raw.count), &extra); put(UInt64(compressed.count), &extra) }
            put(UInt32(0x04034b50), &data); put(UInt16(zip64 ? 45 : 20), &data); put(flags, &data); put(method, &data)
            put(UInt16(0), &data); put(UInt16(0), &data); put(descriptor ? UInt32(0) : checksum, &data)
            put(zip64 ? UInt32.max : descriptor ? 0 : UInt32(compressed.count), &data)
            put(zip64 ? UInt32.max : descriptor ? 0 : UInt32(raw.count), &data)
            put(UInt16(bytes.count), &data); put(UInt16(extra.count), &data); data.append(bytes); data.append(extra); data.append(compressed)
            if descriptor {
                put(UInt32(0x08074b50), &data); put(checksum, &data)
                if zip64 { put(UInt64(compressed.count), &data); put(UInt64(raw.count), &data) }
                else { put(UInt32(compressed.count), &data); put(UInt32(raw.count), &data) }
            }
            extra = Data()
            if zip64 { put(UInt16(1), &extra); put(UInt16(24), &extra); put(UInt64(raw.count), &extra); put(UInt64(compressed.count), &extra); put(offset, &extra) }
            put(UInt32(0x02014b50), &central); put(UInt16(0x031e), &central); put(UInt16(zip64 ? 45 : 20), &central)
            put(flags, &central); put(method, &central); put(UInt16(0), &central); put(UInt16(0), &central); put(checksum, &central)
            put(zip64 ? UInt32.max : UInt32(compressed.count), &central); put(zip64 ? UInt32.max : UInt32(raw.count), &central)
            put(UInt16(bytes.count), &central); put(UInt16(extra.count), &central); put(UInt16(0), &central)
            put(UInt16(0), &central); put(UInt16(0), &central); put(UInt32(0), &central); put(zip64 ? UInt32.max : UInt32(offset), &central)
            central.append(bytes); central.append(extra)
        }
        let offset = UInt64(data.count); data.append(central)
        if zip64 {
            let record = UInt64(data.count)
            put(UInt32(0x06064b50), &data); put(UInt64(44), &data); put(UInt16(45), &data); put(UInt16(45), &data)
            put(UInt32(0), &data); put(UInt32(0), &data); put(UInt64(files.count), &data); put(UInt64(files.count), &data)
            put(UInt64(central.count), &data); put(offset, &data)
            put(UInt32(0x07064b50), &data); put(UInt32(0), &data); put(record, &data); put(UInt32(1), &data)
        }
        put(UInt32(0x06054b50), &data); put(UInt16(0), &data); put(UInt16(0), &data)
        put(zip64 ? UInt16.max : UInt16(files.count), &data); put(zip64 ? UInt16.max : UInt16(files.count), &data)
        put(zip64 ? UInt32.max : UInt32(central.count), &data); put(zip64 ? UInt32.max : UInt32(offset), &data); put(UInt16(0), &data)
        return data
    }
    static func inline(_ coordinate: String, _ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        return "<c r=\"\(coordinate)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escaped)</t></is></c>"
    }
    static func sheet(_ content: String) -> String { "<?xml version=\"1.0\" encoding=\"UTF-8\"?><worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\"><sheetData>\(content)</sheetData></worksheet>" }
    static func files(sheets: [(String, String)], shared: String? = nil, target: String? = nil, external: Bool = false) -> [(String, Data)] {
        let ns = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let root = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"office\" Type=\"\(ns)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>"
        let workbook = "<workbook xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\" xmlns:r=\"\(ns)\"><sheets>" + sheets.enumerated().map { "<sheet name=\"\($0.element.0)\" sheetId=\"\($0.offset + 1)\" r:id=\"r\($0.offset)\"/>" }.joined() + "</sheets></workbook>"
        var relationships = sheets.enumerated().map { "<Relationship Id=\"r\($0.offset)\" Type=\"\(ns)/worksheet\" Target=\"\(target ?? "worksheets/sheet\($0.offset).xml")\"\(external ? " TargetMode=\"External\"" : "")/>" }.joined()
        if shared != nil { relationships += "<Relationship Id=\"strings\" Type=\"\(ns)/sharedStrings\" Target=\"sharedStrings.xml\"/>" }
        relationships = "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">" + relationships + "</Relationships>"
        var types = "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/>"
        for i in sheets.indices { types += "<Override PartName=\"/xl/worksheets/sheet\(i).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }
        if shared != nil { types += "<Override PartName=\"/xl/sharedStrings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml\"/>" }; types += "</Types>"
        var result = [("[Content_Types].xml", Data(types.utf8)), ("_rels/.rels", Data(root.utf8)), ("xl/workbook.xml", Data(workbook.utf8)), ("xl/_rels/workbook.xml.rels", Data(relationships.utf8))]
        for (i, sheet) in sheets.enumerated() { result.append(("xl/worksheets/sheet\(i).xml", Data(sheet.1.utf8))) }
        if let shared { result.append(("xl/sharedStrings.xml", Data(shared.utf8))) }
        return result
    }
}
