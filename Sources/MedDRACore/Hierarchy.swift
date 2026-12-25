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
        let key = "down:\(row)" + (includeNonCurrent ? "" : ":current")
        return TermPage(items: table.ids(key, offset: max(0,offset), limit: min(max(0,limit),1000)).compactMap { term(at:Int($0)) }, total: table.postingCount(key:key))
    }
    public func indexOfChild(_ child: MedDRATerm, under parent: MedDRATerm, includeNonCurrent: Bool = false) -> Int? {
        guard let parentRow = row(of:parent), let childRow = row(of:child) else { return nil }
        let key = "down:\(parentRow)" + (includeNonCurrent ? "" : ":current")
        var lo = 0, hi = table.postingCount(key:key)
        while lo < hi {
            let mid = (lo + hi) / 2
            guard let value = table.ids(key,offset:mid,limit:1).first else { return nil }
            if value < childRow { lo = mid + 1 } else { hi = mid }
        }
        return table.ids(key,offset:lo,limit:1).first == childRow ? lo : nil
    }
    public func pathsPage(for term: MedDRATerm, offset: Int = 0, limit: Int = 50, filter: String? = nil) -> PathPage {
        let level = term.level == .llt ? TermLevel.pt : term.level
        let code = term.level == .llt ? term.parentPT : term.code
        let key = "path:\(level.rawValue):\(code)"
        let count = table.postingCount(key:key) / 5
        let start = min(max(0,offset),count), size = max(0,min(limit,200))
        func decode(_ i: Int) -> HierarchyPath? {
            let c = table.ids(key,offset:i*5,limit:5)
            guard c.count == 5, let soc=self.term(code:c[3],level:.soc), let hlgt=self.term(code:c[2],level:.hlgt), let hlt=self.term(code:c[1],level:.hlt), let pt=self.term(code:c[0],level:.pt) else { return nil }
            return HierarchyPath(soc:soc,hlgt:hlgt,hlt:hlt,pt:pt,llt:term.level == .llt ? term:nil,isPrimary:c[4]==1)
        }
        let query = filter.map { ClinicalLinguistics.normalize($0) } ?? ""
        if query.isEmpty {
            let end = start + min(size,count-start)
            return PathPage(items:(start..<end).compactMap(decode),total:count,nextOffset:end<count && size>0 ? end:nil)
        }
        // Resolve a new filter once per immutable reader; subsequent pages decode only their range.
        let cacheKey=key+"\u{0}"+query
        let matching:[Int]
        if let cached=cachedPathOffsets(cacheKey) { matching=cached }
        else {
            matching=(0..<count).filter { i in
                guard let path=decode(i) else { return false }
                return [path.soc,path.hlgt,path.hlt,path.pt].contains { ClinicalLinguistics.normalize($0.zh+" "+$0.en+" "+String($0.code)).contains(query) }
            }
            cachePathOffsets(matching,key:cacheKey)
        }
        let pageStart=min(max(0,offset),matching.count),end=pageStart+min(size,matching.count-pageStart)
        return PathPage(items:matching[pageStart..<end].compactMap(decode),total:matching.count,nextOffset:end<matching.count && size>0 ? end:nil)
    }
    public func paths(for term: MedDRATerm) -> [HierarchyPath] {
        var items = [HierarchyPath](), offset = 0
        while true {
            let page = pathsPage(for:term,offset:offset,limit:200); items += page.items
            guard let next = page.nextOffset else { return items }; offset = next
        }
    }
    public func primarySOC(for term: MedDRATerm) -> PrimarySOC? {
        guard let soc=self.term(code:term.primarySOC,level:.soc) else { return nil }
        return PrimarySOC(code:soc.code,abbrev:table.text("soc:\(soc.code):abbrev") ?? "",zh:soc.zh,en:soc.en)
    }
}

public struct PathPage: Sendable { public let items: [HierarchyPath]; public let total: Int; public let nextOffset: Int? }

extension Mdx2Reader {
    func containsSOC(term:MedDRATerm,codes:Set<UInt32>) -> Bool {
        let level=term.level == .llt ? TermLevel.pt:term.level, code=term.level == .llt ? term.parentPT:term.code
        guard let range=table.lookup("path:\(level.rawValue):\(code)") else { return false }
        for offset in stride(from:range.lowerBound+12,to:range.upperBound,by:20) {
            if codes.contains(Mdx2Format.uint(table.data,offset)) { return true }
        }
        return false
    }
}
