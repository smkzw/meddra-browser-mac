import Foundation

public struct TermPage: Sendable {
    public let items: [MedDRATerm]
    public let total: Int
}
public struct HierarchyPath: Sendable, Equatable {
    public let soc: MedDRATerm
    public let hlgt: MedDRATerm
    public let hlt: MedDRATerm
    public let pt: MedDRATerm
    public let llt: MedDRATerm?
    public let isPrimary: Bool
}
public struct PrimarySOC: Sendable, Equatable {
    public let code: UInt32
    public let abbrev: String
    public let zh: String
    public let en: String
}
extension Mdx2Reader {
    public func term(code: UInt32, level: TermLevel) -> MedDRATerm? { terms(code:code).first{$0.level==level} }
    func row(of term: MedDRATerm) -> UInt32? {
        var lo=0,hi=count
        while lo<hi { let mid=(lo+hi)/2; if (value(0,mid),value(1,mid)) < (term.code,term.level.rawValue) { lo=mid+1 } else { hi=mid } }
        return lo<count && value(0,lo)==term.code && value(1,lo)==term.level.rawValue ? UInt32(lo):nil
    }
    public func roots() -> [MedDRATerm] { table.ids("roots").compactMap{term(at:Int($0))} }
    public func children(of parent: MedDRATerm, offset: Int=0, limit: Int=50, includeNonCurrent: Bool=false) -> TermPage {
        guard let row=row(of:parent) else { return TermPage(items:[],total:0) }
        let items=table.ids("down:\(row)").compactMap{term(at:Int($0))}.filter{includeNonCurrent || $0.current}
        return TermPage(items:Array(items.dropFirst(max(0,offset)).prefix(max(0,min(limit,1000)))),total:items.count)
    }
    public func paths(for term: MedDRATerm) -> [HierarchyPath] {
        let level=term.level == .llt ? TermLevel.pt:term.level
        let code=term.level == .llt ? term.parentPT:term.code
        let values=table.ids("path:\(level.rawValue):\(code)")
        var result=[HierarchyPath](), seen=Set<String>()
        for at in stride(from:0,to:values.count-values.count%5,by:5) {
            let codes=Array(values[at..<(at+5)]), key=codes.map(String.init).joined(separator:":")
            guard seen.insert(key).inserted,let soc=self.term(code:codes[3],level:.soc),let hlgt=self.term(code:codes[2],level:.hlgt),let hlt=self.term(code:codes[1],level:.hlt),let pt=self.term(code:codes[0],level:.pt) else { continue }
            result.append(HierarchyPath(soc:soc,hlgt:hlgt,hlt:hlt,pt:pt,llt:term.level == .llt ? term:nil,isPrimary:codes[4]==1))
        }
        let order=Dictionary(uniqueKeysWithValues:roots().enumerated().map{($0.element.code,$0.offset)})
        return result.sorted { a,b in
            if a.isPrimary != b.isPrimary { return a.isPrimary }
            return (order[a.soc.code] ?? 999,a.hlgt.code,a.hlt.code,a.pt.code)<(order[b.soc.code] ?? 999,b.hlgt.code,b.hlt.code,b.pt.code)
        }
    }
    public func primarySOC(for term: MedDRATerm) -> PrimarySOC? {
        guard let soc=self.term(code:term.primarySOC,level:.soc) else { return nil }
        return PrimarySOC(code:soc.code,abbrev:table.text("soc:\(soc.code):abbrev") ?? "",zh:soc.zh,en:soc.en)
    }
}
