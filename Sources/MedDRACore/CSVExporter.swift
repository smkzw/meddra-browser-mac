import Foundation
import CryptoKit

public enum CSVExporter {
    static let standard = ["SUBJID", "VERBATIM", "LLT_CODE", "LLT_NAME", "PT_CODE", "PT_NAME", "SOC_CODE", "SOC_NAME", "AUDIT_PROVENANCE", "TERM_TYPE"]
    static let escapeHeader = "CSV_ESCAPE"
    static let escapeVersion = "MedDRA-1"

    public static func neutralized(_ value: String) -> String {
        if value.hasPrefix("'"), let next = value.dropFirst().first,
           next.isWhitespace || "'=+-@".contains(next) { return "'" + value }
        let prefix = value.prefix { $0.isWhitespace }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if prefix.contains(where: { $0 == "\t" || $0 == "\r" || $0 == "\n" || $0 == "\r\n" }) || trimmed.first.map({ "=+-@".contains($0) }) == true { return "'" + value }
        return value
    }
    public static func encode(rows: [[String]]) -> Data {
        let lines = rows.map { row in row.map { "\"" + neutralized($0).replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",") }
        return Data(("\u{feff}" + lines.joined(separator: "\r\n") + "\r\n").utf8)
    }
    private static let baseHeaders = ["词典版本", "索引签名", "审阅状态", "原词", "编码类型", "源文件", "来源Sheet", "来源列", "原始行号"]
    private static func metaHeaders(_ snapshot: CodingSnapshot) -> [String] {
        snapshot.selectedMetaColumns.map { reference in
            let name = snapshot.items.lazy.flatMap { $0.term.occurrences }.lazy.flatMap(\.metadata).first { $0.column == reference }?.name ?? "列\(reference.columnIndex + 1)"
            return "\(reference.sheetName) · \(name) [\(reference.columnIndex + 1)]"
        }
    }
    private static let typeLabels: [CodingType:String] = [.procedure:"手术", .other:"其他"]
    private static func base(_ snapshot: CodingSnapshot, _ item: CodingItem, _ occurrence: ListingOccurrence) -> [String] {
        [snapshot.dictionary.version, snapshot.dictionary.sourceSignature, item.decision.automaticSource != nil || item.decision.inheritedFromBaseline ? "已匹配" : (item.decision.state == .modified || item.decision.state == .accepted ? "已调整" : item.decision.state.labelZh), item.term.rawTerm,
         typeLabels[item.term.codingType] ?? item.term.codingType.rawValue, snapshot.sourceFilename, occurrence.sheet, String(occurrence.column + 1), String(occurrence.row)]
    }
    private static func metadata(_ snapshot: CodingSnapshot, _ occurrence: ListingOccurrence) -> [String] {
        snapshot.selectedMetaColumns.map { reference in occurrence.metadata.first { $0.column == reference }?.value ?? "" }
    }
    // All three files must partition the exact preview. Reject stale or incomplete positions.
    static func validatePositions(_ items: [CodingItem], scope: CodingScope) throws {
        guard case .positions(let expected, _) = scope else { return }
        var remaining = expected
        for item in items {
            for occurrence in item.term.occurrences {
                guard remaining.remove(OccurrenceKey(occurrence)) != nil else { throw CodingError.invalidTerm }
            }
        }
        guard remaining.isEmpty else { throw CodingError.invalidTerm }
    }

    private static func validate(_ snapshot: CodingSnapshot, reader: Mdx2Reader) throws {
        if case .versionLocked(let reason) = snapshot.status { throw CodingError.versionLocked(reason) }
        if let reason = CodingSession.lockReason(bound: snapshot.dictionary, current: DictionaryIdentity(reader: reader)) { throw CodingError.versionLocked(reason) }
    }
    static func coded(snapshot: CodingSnapshot, reader: Mdx2Reader) throws -> Data {
        var result = Data([0xef,0xbb,0xbf])
        try codedRows(snapshot:snapshot,reader:reader) { result.append(line($0)) }
        return result
    }
    static func line(_ row:[String]) -> Data {
        Data((row.map { "\"" + neutralized($0).replacingOccurrences(of:"\"",with:"\"\"") + "\"" }.joined(separator:",") + "\r\n").utf8)
    }
    static func codedRows(snapshot: CodingSnapshot, reader: Mdx2Reader, emit: ([String]) throws -> Void) throws {
        try validate(snapshot, reader: reader)
        let codeHeaders = ["LLT代码", "LLT中文", "LLT英文", "PT代码", "PT中文", "PT英文", "主SOC代码", "主SOC中文", "主SOC英文"]

        let context = Array(ListingParser.clinicalColumns.dropFirst())
        try emit(baseHeaders + codeHeaders + metaHeaders(snapshot) + ["备注", escapeHeader] + standard + context)
        for item in snapshot.items where item.decision.state == .accepted || item.decision.state == .modified {
            try Task.checkCancellation()
            try CodingSession.validateDecision(item.decision, term: item.term, reader: reader)
            let (llt, pt, soc) = try CodingSession.validatedCodes(llt: item.decision.lltCode, pt: item.decision.ptCode, reader: reader)
            let codes = [String(llt.code), llt.zh, llt.en, String(pt.code), pt.zh, pt.en, String(soc.code), soc.zh, soc.en]
            let audit = item.decision.inheritedFromBaseline ? "沿用上轮签核" : item.decision.automaticSource ?? item.decision.state.labelZh
            let summary = [item.term.rawTerm, String(llt.code), llt.zh.isEmpty ? llt.en : llt.zh,
                           String(pt.code), pt.zh.isEmpty ? pt.en : pt.zh, String(soc.code), soc.zh.isEmpty ? soc.en : soc.zh, audit]
            for occurrence in item.term.occurrences {
                let fields = occurrence.projection(for: item.term.codingType).fields
                let original = base(snapshot, item, occurrence) + codes + metadata(snapshot, occurrence) + [item.decision.note, escapeVersion]
                try emit(original + [fields["SUBJID"] ?? ""] + summary + [occurrence.sourceDomain ?? item.term.codingType.rawValue] + context.map { fields[$0] ?? "" })
            }
        }
    }
    static func exceptions(snapshot: CodingSnapshot, reader: Mdx2Reader) throws -> Data {
        var result = Data([0xef,0xbb,0xbf])
        try exceptionRows(snapshot:snapshot,reader:reader) { result.append(line($0)) }
        return result
    }
    static func exceptionRows(snapshot: CodingSnapshot, reader: Mdx2Reader, emit: ([String]) throws -> Void) throws {
        try validate(snapshot, reader: reader)
        try emit(baseHeaders + metaHeaders(snapshot) + ["备注", "拆分建议参考"])
        let engine = SearchEngine(reader: reader)
        for item in snapshot.items where item.decision.state == .pending || item.decision.state == .querySplit {
            try Task.checkCancellation()
            let alert = item.suggestion?.compoundAlert ?? (CodingSession.hasCompound(item.term, reader: reader) ? engine.search(item.term.rawTerm).compoundAlert : nil)
            let reference = alert?.segments.map { segment in
                let choices = segment.candidates.map { hit in
                    let pt = hit.term.level == .llt ? hit.term.parentPT : hit.term.code
                    let soc = hit.primarySOC.map { "\($0.code) \($0.zh) / \($0.en)" } ?? "未确定"
                    return "\(hit.term.level == .llt ? "LLT" : "PT") \(hit.term.code) \(hit.term.zh) / \(hit.term.en)，PT \(pt)，主 SOC \(soc)"
                }.joined(separator: "；")
                return "\(segment.text)：\(choices.isEmpty ? "暂无参考候选，请人工核查" : choices)"
            }.joined(separator: " | ") ?? ""
            for occurrence in item.term.occurrences { try emit(base(snapshot, item, occurrence) + metadata(snapshot, occurrence) + [item.decision.note, reference]) }
        }

    }
}

extension CSVExporter {
    static func write(snapshot: CodingSnapshot, reader:Mdx2Reader, url:URL, exceptions:Bool) throws -> (rows:Int, sha256:String) {
        guard FileManager.default.createFile(atPath:url.path,contents:nil) else { throw CocoaError(.fileWriteUnknown) }
        let handle = try FileHandle(forWritingTo:url)
        defer { try? handle.close() }
        var buffer = Data([0xef,0xbb,0xbf]), digest = SHA256(), rows = -1 // Exclude the header.
        func flush() throws {
            try handle.write(contentsOf:buffer)
            digest.update(data:buffer)
            buffer.removeAll(keepingCapacity:true)
        }
        func emit(_ row:[String]) throws {
            try Task.checkCancellation(); buffer.append(line(row)); rows += 1
            if buffer.count >= 65536 { try flush() }
        }
        if exceptions { try exceptionRows(snapshot:snapshot,reader:reader,emit:emit) }
        else { try codedRows(snapshot:snapshot,reader:reader,emit:emit) }
        try flush(); try handle.synchronize()
        return (rows,digest.finalize().map { String(format:"%02x",$0) }.joined())
    }
}
