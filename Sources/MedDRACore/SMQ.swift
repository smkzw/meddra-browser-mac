import Foundation

public struct SMQ: Sendable, Identifiable {
    public var id: UInt32 { code }
    public let code: UInt32
    public let zh: String
    public let en: String
    public let descriptionZh: String
    public let descriptionEn: String
    public let sourceZh: String
    public let sourceEn: String
    public let noteZh: String
    public let noteEn: String
    public let level: Int
    public let status: String
    public let algorithm: String
    public let version: String
}
public struct SMQMember: Sendable {
    public let smqCode: UInt32
    public let termCode: UInt32
    public let termLevel: Int
    public let scope: Int
    public let category: String
    public let weight: Int
    public let status: String
    public let term: MedDRATerm?
    public var scopeLabelZh: String { scope==2 ? "狭义":scope==1 ? "广义":"子 SMQ" }
}
public struct SMQMemberPage: Sendable { public let items: [SMQMember]; public let total: Int }
extension Mdx2Reader {
    public func smq(code: UInt32, includeNonCurrent: Bool=false) -> SMQ? {
        func get(_ field: String)->String { table.text("sq:\(code):"+field) ?? "" }
        guard !get("status").isEmpty, includeNonCurrent || get("status")=="A" else { return nil }
        return SMQ(code:code,zh:get("zh:name"),en:get("en:name"),descriptionZh:get("zh:description"),descriptionEn:get("en:description"),sourceZh:get("zh:source"),sourceEn:get("en:source"),noteZh:get("zh:note"),noteEn:get("en:note"),level:Int(get("level")) ?? 0,status:get("status"),algorithm:get("algorithm"),version:get("version"))
    }
    func member(_ index: UInt32) -> SMQMember? {
        func val(_ c:Int)->UInt32? {
            guard let r=table.lookup("mc:\(c)"), Int(index)<r.count/4 else { return nil }
            return Mdx2Format.uint(table.data,r.lowerBound+Int(index)*4)
        }
        guard let code=val(0),let tc=val(1),let l=val(2),let s=val(3),let c=val(4),let w=val(5),let status=val(6),let cs=UnicodeScalar(c),let ss=UnicodeScalar(status) else { return nil }
        return SMQMember(smqCode:code,termCode:tc,termLevel:Int(l),scope:Int(s),category:String(cs),weight:Int(w),status:String(ss),term:l==4 ? term(code:tc,level:.pt):l==5 ? term(code:tc,level:.llt):nil)
    }
    public func smqMembers(code: UInt32, offset:Int=0, limit:Int=50, scope:Int?=nil, category:String?=nil, includeNonCurrent:Bool=false) -> SMQMemberPage {
        guard smq(code:code,includeNonCurrent:includeNonCurrent) != nil else { return SMQMemberPage(items:[],total:0) }
        var total=0,items=[SMQMember]()
        for id in table.ids("sm:\(code)") {
            guard let m=member(id), (includeNonCurrent || (m.status=="A" && (m.term?.current ?? true) && (m.termLevel != 0 || smq(code:m.termCode) != nil))), scope == nil || m.scope==scope, category == nil || m.category==category else { continue }
            if total>=max(0,offset) && items.count<max(0,limit) { items.append(m) };total+=1
        }
        return SMQMemberPage(items:items,total:total)
    }
    public func smqs(containing term:MedDRATerm, includeNonCurrent:Bool=false)->[SMQ] {
        var codes=Set<UInt32>()
        let related=term.level == .llt ? [term.code,term.parentPT]:[term.code]
        for code in related {
            for m in table.ids("sr:\(code)").compactMap(member) where includeNonCurrent || (m.status=="A" && (m.term?.current ?? true)) {
                if m.termLevel==4 && (code==term.parentPT || term.level == .pt) || m.termLevel==5 && code==term.code { codes.insert(m.smqCode) }
            }
        }
        if term.level == .pt {
            for child in (row(of:term).map{table.ids("down:\($0)")} ?? []).compactMap({self.term(at:Int($0))}).filter({includeNonCurrent || $0.current}) {
                for m in table.ids("sr:\(child.code)").compactMap(member) where includeNonCurrent || m.status=="A" { codes.insert(m.smqCode) }
            }
        }
        var queue=codes.sorted(),cursor=0
        while cursor<queue.count {
            let child=queue[cursor];cursor+=1
            for m in table.ids("sr:\(child)").compactMap(member) where m.termLevel==0 && (includeNonCurrent || m.status=="A") {
                if smq(code:m.smqCode,includeNonCurrent:includeNonCurrent) != nil && codes.insert(m.smqCode).inserted { queue.append(m.smqCode) }
            }
        }
        return codes.sorted().compactMap{smq(code:$0,includeNonCurrent:includeNonCurrent)}
    }
    public func searchSMQ(_ query:String, includeNonCurrent:Bool=false)->[SMQ] {
        let n=ClinicalLinguistics.normalize(query)
        var memberCodes=UInt32(query).map{Set(table.ids("sr:\($0)").compactMap(member).filter{includeNonCurrent || ($0.status=="A" && ($0.term?.current ?? true))}.map(\.smqCode))} ?? []
        if let code=UInt32(query) { for term in terms(code:code) { memberCodes.formUnion(smqs(containing:term,includeNonCurrent:includeNonCurrent).map(\.code)) } }
        let grams=ClinicalLinguistics.grams(n).map{Set(table.ids("sg:"+$0))}.sorted{$0.count<$1.count}
        var possible=Set(table.ids("smqs"))
        if n.count>=2 && UInt32(n)==nil { for set in grams { possible.formIntersection(set) } }
        possible.formUnion(memberCodes)
        return possible.sorted().filter { code in
            n.isEmpty || String(code).contains(n) || memberCodes.contains(code) || ["zh","en"].contains{ (table.text("sq:\(code):\($0):normalized") ?? "").contains(n) }
        }.compactMap{smq(code:$0,includeNonCurrent:includeNonCurrent)}
    }
    public func exportSMQCSV(code:UInt32,includeNonCurrent:Bool=false)->String {
        func cell(_ s:String)->String { let t=s.trimmingCharacters(in:.whitespacesAndNewlines);let safe=t.first.map{"=+-@".contains($0)} == true ? "'"+s:s;return "\""+safe.replacingOccurrences(of:"\"",with:"\"\"")+"\"" }
        var lines=[["SMQ代码","术语代码","层级","中文术语","英文术语","范围","Category","Weight","Status","词典版本","索引签名"].map(cell).joined(separator:",")]
        for m in smqMembers(code:code,limit:Int.max,includeNonCurrent:includeNonCurrent).items {
            lines.append([String(code),String(m.termCode),String(m.termLevel),m.term?.zh ?? "",m.term?.en ?? "",m.scopeLabelZh,m.category,String(m.weight),m.status,dictionaryVersion,sourceSignature].map(cell).joined(separator:","))
        }
        return "\u{feff}"+lines.joined(separator:"\r\n")+"\r\n"
    }
}

public struct SMQMembershipSummary: Sendable {
    public let smq: SMQ
    public let scope: Int
    public let category: String
    public let memberCode: UInt32
    public let memberLevel: Int
    public let status: String
}
public enum SMQMatchSource: String, Sendable { case name, code, member, description }
public struct SMQSearchHit: Sendable {
    public let smq: SMQ
    public let matchSource: SMQMatchSource
}
extension Mdx2Reader {
    /// Exact stored membership records, including inherited parent-SMQ records.
    /// A SMQ may have multiple records with distinct scopes/categories.
    public func smqMembershipSummaries(for term: MedDRATerm, includeNonCurrent: Bool = false) -> [SMQMembershipSummary] {
        guard includeNonCurrent || term.current else { return [] }
        return table.ids("membership:\(term.id)" + (includeNonCurrent ? "":":current")).compactMap { id in
            guard let m = member(id), includeNonCurrent || (m.status == "A" && (m.term?.current ?? true)),
                  let group = smq(code:m.smqCode,includeNonCurrent:includeNonCurrent) else { return nil }
            return SMQMembershipSummary(smq:group,scope:m.scope,category:m.category,memberCode:m.termCode,memberLevel:m.termLevel,status:m.status)
        }
    }
    public func searchSMQRanked(_ query: String, includeNonCurrent: Bool = false) -> [SMQSearchHit] {
        let n = ClinicalLinguistics.normalize(query)
        var groups=Dictionary(uniqueKeysWithValues:searchSMQ(query,includeNonCurrent:includeNonCurrent).map { ($0.code,$0) })
        var members=Set<UInt32>()
        let relatedTerms=UInt32(n).map { terms(code:$0) } ?? table.ids("n:"+n).compactMap { term(at:Int($0)) }
        for term in relatedTerms {
            for summary in smqMembershipSummaries(for:term,includeNonCurrent:includeNonCurrent) {
                members.insert(summary.smq.code);groups[summary.smq.code]=summary.smq
            }
        }
        func source(_ group: SMQ) -> SMQMatchSource {
            if [group.zh,group.en].contains(where:{ ClinicalLinguistics.normalize($0).contains(n) }) { return .name }
            if String(group.code).contains(n) { return .code }
            if members.contains(group.code) { return .member }
            return .description
        }
        let rank: [SMQMatchSource:Int] = [.name:0,.code:1,.member:2,.description:3]
        return groups.values.map { SMQSearchHit(smq:$0,matchSource:source($0)) }.sorted {
            (rank[$0.matchSource]!, $0.smq.code) < (rank[$1.matchSource]!, $1.smq.code)
        }
    }
}
