import Foundation

/// Bounded top-level JSON framing. Values are validated by Foundation's JSON parser/decoder;
/// this scanner only locates complete values and never interprets patient text.
private struct DraftJSONCursor {
    let data:Data
    var at=0
    mutating func whitespace() { while at<data.count && [UInt8(9),10,13,32].contains(data[at]) { at += 1 } }
    mutating func take(_ byte:UInt8) throws {
        whitespace();guard at<data.count,data[at]==byte else { throw CodingError.invalidDraft("草稿 JSON 结构无效") };at += 1
    }
    mutating func value() throws -> Data {
        whitespace();let start=at
        var depth=0,inString=false,escaped=false
        while at<data.count {
            let c=data[at]
            if inString {
                if escaped { escaped=false }
                else if c==92 { escaped=true }
                else if c==34 { inString=false;if depth==0 { at += 1;break } }
            } else {
                if c==34 { inString=true }
                else if c==123 || c==91 { depth += 1;guard depth<=64 else { throw CodingError.invalidDraft("草稿 JSON 嵌套过深") } }
                else if c==125 || c==93 {
                    if depth==0 { break };depth -= 1
                    if depth==0 { at += 1;break }
                } else if depth==0 && (c==44 || [UInt8(9),10,13,32].contains(c)) { break }
            }
            at += 1
        }
        guard at>start,!inString,depth==0 else { throw CodingError.invalidDraft("草稿 JSON 值不完整") }
        return data.subdata(in:start..<at)
    }
    mutating func array<T:Decodable>(_ type:T.Type, decoder:JSONDecoder, validate:(Data)throws->Void) throws -> [T] {
        try take(91);var values=[T]();whitespace()
        if at<data.count,data[at]==93 { at += 1;return values }
        while true {
            try Task.checkCancellation()
            let bytes=try value();try validate(bytes);values.append(try decoder.decode(type,from:bytes))
            guard values.count<=100_000 else { throw CodingError.invalidDraft("草稿数组超过上限") }
            whitespace();if at<data.count,data[at]==93 { at += 1;return values };try take(44)
        }
    }
}

extension DraftPack {
    /// Writes one term/decision at a time and atomically replaces only after a successful fsync.
    static func write(snapshot:CodingSnapshot,to url:URL) throws {
        try validateListing(ListingExtraction(sourceFilename:snapshot.sourceFilename,columnOverrides:snapshot.columnOverrides,selectedMetaColumns:snapshot.selectedMetaColumns,terms:snapshot.items.map(\.term)))
        let fm=FileManager.default,temp=url.deletingLastPathComponent().appendingPathComponent(".draft-"+UUID().uuidString)
        guard fm.createFile(atPath:temp.path,contents:nil,attributes:[.posixPermissions:0o600]) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? fm.removeItem(at:temp) }
        let file=try FileHandle(forWritingTo:temp);defer { try? file.close() }
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys,.withoutEscapingSlashes];encoder.dateEncodingStrategy = .millisecondsSince1970
        var bytes=0
        func emit(_ data:Data) throws { try Task.checkCancellation();guard data.count<=maximumBytes-bytes else { throw CodingError.invalidDraft("草稿包超过 64 MB") };try file.write(contentsOf:data);bytes += data.count }
        func text(_ text:String) throws { try emit(Data(text.utf8)) }
        func field<T:Encodable>(_ key:String,_ value:T) throws { try text("\""+key+"\":");try emit(encoder.encode(value));try text(",") }
        try text("{");try field("schemaVersion",2);try field("overrides",snapshot.overrides);if let fp=snapshot.fingerprint { try field("fingerprint",fp) };try field("exportedAt",CodingSession.now())
        try field("dictionaryVersion",snapshot.dictionary.version);try field("sourceSignature",snapshot.dictionary.sourceSignature)
        try field("sourceFilename",snapshot.sourceFilename);try field("columnOverrides",snapshot.columnOverrides);try field("selectedMetaColumns",snapshot.selectedMetaColumns)
        try text("\"terms\":[")
        for (i,item) in snapshot.items.enumerated() { if i>0 { try text(",") };try emit(encoder.encode(item.term)) }
        try text("],\"decisions\":[")
        for (i,item) in snapshot.items.enumerated() { if i>0 { try text(",") };try emit(encoder.encode(item.decision)) }
        try text("]}");try file.synchronize();try file.close()
        guard rename(temp.path,url.path)==0 else { throw CocoaError(.fileWriteUnknown) }
    }
    static func readStream(_ data:Data,currentRelease:String,currentSignature:String) throws -> DraftDecodeResult {
        guard data.count<=maximumBytes else { throw CodingError.invalidDraft("草稿包超过 64 MB") }
        var cursor=DraftJSONCursor(data:data),fields=[String:Data](),seen=Set<String>()
        var terms=[ListingTerm](),decisions=[CodingDecision]()
        let decoder=JSONDecoder();decoder.dateDecodingStrategy = .millisecondsSince1970
        let allowed:Set<String>=["schemaVersion","exportedAt","dictionaryVersion","sourceSignature","sourceFilename","columnOverrides","selectedMetaColumns","terms","decisions"]
        try cursor.take(123)
        while true {
            let key=try decoder.decode(String.self,from:cursor.value())
            guard allowed.union(["fingerprint","overrides"]).contains(key),seen.insert(key).inserted else { throw CodingError.invalidDraft("草稿未知或重复字段") }
            try cursor.take(58)
            if key=="terms" {
                terms=try cursor.array(ListingTerm.self,decoder:decoder) { bytes in try validateRecord(bytes,kind:"term") }
            } else if key=="decisions" {
                decisions=try cursor.array(CodingDecision.self,decoder:decoder) { bytes in try validateRecord(bytes,kind:"decision") }
            } else { fields[key]=try cursor.value() }
            cursor.whitespace();if cursor.at<data.count,data[cursor.at]==125 { cursor.at += 1;break };try cursor.take(44)
        }
        cursor.whitespace();guard cursor.at==data.count,allowed.isSubset(of:seen) else { throw CodingError.invalidDraft("草稿字段缺失或尾部内容无效") }
        func field<T:Decodable>(_ key:String,_ type:T.Type) throws -> T { try decoder.decode(type,from:fields[key]!) }
        var pack=DraftPack(schemaVersion:try field("schemaVersion",Int.self),exportedAt:try field("exportedAt",Date.self),dictionaryVersion:try field("dictionaryVersion",String.self),sourceSignature:try field("sourceSignature",String.self),sourceFilename:try field("sourceFilename",String.self),columnOverrides:try field("columnOverrides",[ColumnOverride].self),selectedMetaColumns:try field("selectedMetaColumns",[ColumnReference].self),terms:terms,decisions:decisions)
        pack.fingerprint = try fields["fingerprint"].map { try decoder.decode(String.self,from:$0) }
        pack.overrides = try fields["overrides"].map { try decoder.decode([ScopedDecision].self,from:$0) }
        // Validate the small configuration object with the same fixed schema as Data decoding.
        var config=fields;config["terms"]=Data("[]".utf8);config["decisions"]=Data("[]".utf8)
        var configBytes=Data("{".utf8)
        for (i,key) in config.keys.sorted().enumerated() { if i>0 { configBytes.append(44) };configBytes.append(try JSONEncoder().encode(key));configBytes.append(58);configBytes.append(config[key]!) };configBytes.append(125)
        try validateJSONShape(configBytes);try pack.validate()
        pack = try pack.separatingProcedureDomains()
        let mismatch=DraftMismatch(pack:pack,currentVersion:currentRelease,currentSignature:currentSignature)
        if pack.dictionaryVersion != currentRelease { return .versionMismatch(mismatch) }
        if pack.sourceSignature != currentSignature { return .signatureMismatch(mismatch) }
        return .ready(pack)
    }
    private static func validateRecord(_ bytes:Data,kind:String) throws {
        func object(_ value:Any,_ allowed:Set<String>) throws -> [String:Any] {
            guard let d=value as? [String:Any],Set(d.keys).isSubset(of:allowed) else { throw CodingError.invalidDraft("草稿记录含未知字段") };return d
        }
        let value=try JSONSerialization.jsonObject(with:bytes)
        if kind=="decision" { _ = try object(value,["termID","state","lltCode","ptCode","primarySOCCode","note","updatedAt","baselineSourceName","baselineDictionaryVersion"]);return }
        let term=try object(value,["id","rawTerm","codingType","occurrences"])
        for value in term["occurrences"] as? [Any] ?? [] {
            let occurrence=try object(value,["sheet","column","row","metadata","sourceDomain"])
            for value in occurrence["metadata"] as? [Any] ?? [] {
                let metadata=try object(value,["column","name","value"])
                _ = try object(metadata["column"] as Any,["sheetName","columnIndex"])
            }
        }
    }
}
