import Foundation

public enum MatchChannel: Int, Sendable, Codable, CaseIterable { case c0,c1,c2,c3,c4,c5,c6,c7 }
public enum ClinicalWarningType:String,Sendable,Codable { case crossSOC="cross_soc",compoundAE="compound_ae",upcodingRisk="upcoding_risk",ambiguous,distinctPT="distinct_pt",nonCurrentLLT="non_current_llt" }
public struct ClinicalWarning: Sendable, Equatable { public let type:ClinicalWarningType; public let messageZh:String }
public enum LiteralSelection: String, Sendable {
    case unique = "原词唯一精确匹配"
    case ptCode = "同名现行 LLT 中与父 PT 同码"
    case ptName = "同名现行 LLT 中与父 PT 英文名一致"
    case stableOrder = "同一父 PT 和主 SOC 下按 LLT 代码升序选取"
}
public enum MatchReasonKind: Sendable, Equatable {
    case exact, standard, synonym, modified, phonetic, partial, approximate, spelling, compound, nonCurrent
}
public struct SearchHit: Sendable {
    public let reasonKind: MatchReasonKind
    public let literalSelection: LiteralSelection?
    public let term:MedDRATerm
    public let score:Int
    public let matchChannel:MatchChannel
    public let matchLabelZh:String
    public let explanationZh:String
    public let primarySOC:PrimarySOC?
    public let clinicalWarning:ClinicalWarning?
    public let isEligibleForExactBatchAccept:Bool
}
public struct CompoundSegment:Sendable { public let text:String; public let candidates:[SearchHit] }
public struct CompoundAlert:Sendable { public let segments:[CompoundSegment]; public let reasonZh:String }
public struct SearchResponse:Sendable {
    public let rawQuery:String
    public let plan:QueryPlan
    public let hits:[SearchHit]
    public let compoundAlert:CompoundAlert?
    public let smqs:[SMQ]
}
public struct SearchOptions:Sendable {
    public var levels:Set<TermLevel> = Set(TermLevel.allCases)
    public var socCodes:Set<UInt32> = []
    public var includeNonCurrent=false
    public var ignoreDiacritics=true
    public var includeSMQ = true
    public var limit=50
    public init() {}
}
public enum BooleanOperator:Sendable { case and,or,not }
public enum TextOperator:Sendable { case contains,exact,begins,ends }
public struct SearchCondition:Sendable {
    public var text:String
    public var operation:TextOperator
    public init(_ text:String,operation:TextOperator = .contains) { self.text=text;self.operation=operation }
}
public final class SearchEngine:Sendable {
    public let reader:Mdx2Reader
    public init(reader:Mdx2Reader) { self.reader=reader }
    static func containsTerm(_ host: String, _ needle: String) -> Bool {
        func word(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
        guard let first = needle.first, let last = needle.last else { return false }
        if !word(first) && !word(last) { return host.contains(needle) }
        var start = host.startIndex
        while let match = host.range(of: needle, options:.literal, range:start..<host.endIndex) {
            let left = !word(first) || match.lowerBound == host.startIndex || !word(host[host.index(before:match.lowerBound)])
            let right = !word(last) || match.upperBound == host.endIndex || !word(host[match.upperBound])
            if left && right { return true }
            start = host.index(after:match.lowerBound)
        }
        return false
    }
    private func allowed(_ t:MedDRATerm,_ options:SearchOptions)->Bool {
        options.levels.contains(t.level) && (options.includeNonCurrent || t.current) && (options.socCodes.isEmpty || options.socCodes.contains(t.primarySOC) || reader.containsSOC(term:t,codes:options.socCodes))
    }
    public func search(_ query:String,options:SearchOptions=SearchOptions())->SearchResponse { search(query,options:options,split:true) }
    /// Resolve only literal current LLTs. English duplicates, missing hierarchy
    /// evidence and distinct PT/SOC pairs cannot be resolved by this rule.
    static func preferredLiteral(_ terms: [MedDRATerm], query: String, reader: Mdx2Reader) -> (term: MedDRATerm, reason: LiteralSelection)? {
        guard let first = terms.first, !negated(query),
              let (_, pt, soc) = try? CodingSession.validatedCodes(llt: first.code, pt: first.parentPT, reader: reader),
              terms.allSatisfy({ $0.parentPT == pt.code && $0.primarySOC == soc.code }) else { return nil }
        if terms.count == 1 { return (first, .unique) }
        guard terms.allSatisfy({ $0.zh == query }) else { return nil }
        let ordered = terms.sorted { $0.code < $1.code }
        if let sameCode = ordered.first(where: { $0.code == pt.code }) { return (sameCode, .ptCode) }
        if !pt.en.isEmpty, let sameName = ordered.first(where: { $0.en.lowercased() == pt.en.lowercased() }) {
            return (sameName, .ptName)
        }
        return ordered.first.map { ($0, .stableOrder) }
    }

    private func search(_ query:String,options:SearchOptions,split:Bool)->SearchResponse {
        let plan=ClinicalLinguistics.plan(query,ignoreDiacritics:options.ignoreDiacritics)
        let n=options.ignoreDiacritics ? plan.normalized : ClinicalLinguistics.normalize(query)
        if n.isEmpty { return SearchResponse(rawQuery:query,plan:plan,hits:[],compoundAlert:nil,smqs:[]) }
        var decoded=[UInt32:MedDRATerm](), socCache=[UInt32:PrimarySOC]()
        func term(_ row:UInt32)->MedDRATerm? {
            if let cached=decoded[row] { return cached }
            let value=reader.term(at:Int(row));decoded[row]=value;return value
        }
        func soc(_ t:MedDRATerm)->PrimarySOC? {
            if let value=socCache[t.primarySOC] { return value }
            let value=reader.primarySOC(for:t);socCache[t.primarySOC]=value;return value
        }
        let negated = Self.negated(n)
        let literal=reader.table.ids("raw:"+query).compactMap{term($0)}
        let exactLLTs=literal.filter{$0.level == .llt && $0.current}
        let preferred = Self.preferredLiteral(exactLLTs, query: query, reader: reader)
        let segments=split ? ClinicalLinguistics.compoundSegments(query,reader:reader):[]
        var hits=[String:SearchHit](), cautions=[String:ClinicalWarning]()
        let labels=["完全匹配","标准术语匹配","临床同义与缩写","去除修饰语后匹配","拼音与同音纠错","部分词义匹配","拼写与易混淆提示","SMQ 与复合事件"]
        func offer(_ ids:[UInt32],_ score:Int,_ channel:MatchChannel,_ reason:String,_ warning:ClinicalWarning?=nil,investigations:Bool=false,kind:MatchReasonKind?=nil) {
            for id in ids {
                guard let t=term(id),allowed(t,options) else { continue }
                let soc=soc(t)
                if investigations && t.primarySOC != 10022891 { continue }
                if !options.ignoreDiacritics {
                    let names = [t.zh,t.en].filter { !$0.isEmpty }
                    let folded = names.contains { ClinicalLinguistics.normalize($0).contains(n) }
                    if folded && !names.contains(where:{ ClinicalLinguistics.normalize($0,ignoreDiacritics:false).contains(plan.normalized) }) { continue }
                }
                if channel != .c0 && negated && !Self.negated(t.zh) && !Self.negated(t.en) { continue }
                if let warning { cautions[t.id]=warning }
                let literalMatch = channel == .c0 && score == 100 && t.level == .llt && t.current
                    && preferred?.term.code == t.code && (t.zh == query || t.en == query) && warning == nil && segments.isEmpty
                let selection = literalMatch ? preferred?.reason : nil
                // A deterministic tie-break provides a coding result, not evidence of a unique preferred LLT.
                let eligible = selection != nil && selection != .stableOrder
                let unresolved = channel == .c0 && score == 100 && t.level == .llt && t.current && exactLLTs.count > 1 && preferred == nil
                let w=warning ?? (unresolved ? ClinicalWarning(type: .ambiguous, messageZh: "同名现行 LLT 的归属需核实") : nil) ?? (!t.current ? ClinicalWarning(type:.nonCurrentLLT,messageZh:"非现行 LLT"):nil)
                let actualScore = channel == .c0 && score==100 && t.level != .llt && UInt32(query)==nil ? 99:score
                let kinds:[MatchReasonKind] = [.exact,.standard,.synonym,.modified,.phonetic,.partial,.spelling,.compound]
                let hit=SearchHit(reasonKind:t.current ? (kind ?? kinds[channel.rawValue]) : .nonCurrent,literalSelection:selection,term:t,score:actualScore,matchChannel:channel,matchLabelZh:labels[channel.rawValue],explanationZh:reason,primarySOC:soc,clinicalWarning:w,isEligibleForExactBatchAccept:eligible)
                if let old=hits[t.id],old.matchChannel.rawValue<channel.rawValue || (old.matchChannel==channel && old.score>=score) { continue }
                hits[t.id]=hit
            }
        }
        offer(reader.table.ids("raw:"+query),100,.c0,"精确术语命中")
        offer(reader.table.ids("n:"+n),99,.c0,"标准术语匹配",kind:.standard)
        if let code=UInt32(query),query.count==8 { offer(reader.terms(code:code).compactMap{reader.row(of:$0)},100,.c0,"代码精确匹配") }
        if query.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || CharacterSet.whitespaces.contains($0) || "-'".unicodeScalars.contains($0) }) { offer(reader.table.ids("uk:"+ClinicalLinguistics.englishKey(query)),96,.c1,"英美拼写、词序或复数词形归一") }
        for key in ClinicalLinguistics.officialVariants(n) {
            offer(reader.table.ids("n:"+key),96,.c1,"中英文间空格或比值分隔符归一")
        }
        if segments.isEmpty {
            for key in ClinicalLinguistics.trendVariants(n) {
                offer(reader.table.ids("n:"+key),91,.c2,"趋势匹配")
            }
        }
        offer(reader.table.ids("alias:"+n),92,.c2,"官方同义词")
        let words=n.split(separator:" ").map(String.init)
        if words.count>1 && words.count<=12 {
            for i in words.indices {
                let alternatives=(reader.table.text("syn:"+words[i]) ?? "").split(separator:"\n").prefix(12)
                for alternative in alternatives where alternative != words[i] {
                    var revised=words;revised[i]=String(alternative)
                    offer(reader.table.ids("n:"+revised.joined(separator:" ")),88,.c2,"官方同义词组匹配")
                }
            }
        }
        for (rule, source, normalizedTarget) in ClinicalLinguistics.normalizedRules {
            var target:String?=nil
            if rule.tier=="L2" {
                if n==source && rule.source != "PT" { target=rule.target }
                else if rule.investigations==true {
                    var bases=[source,normalizedTarget]
                    if rule.target.hasPrefix("血") { bases.append(ClinicalLinguistics.normalize(String(rule.target.dropFirst()))) }
                    if rule.source=="GLU" { bases.append("血糖") }
                    guard let base=bases.sorted(by:{$0.count>$1.count}).first(where:{n.hasPrefix($0)}) else { continue }
                    let tail=String(n.dropFirst(base.count)).trimmingCharacters(in:.whitespaces)
                    let dirs=["↑":"升高","增高":"升高","高":"升高","偏高":"升高","升高":"升高","↓":"降低","低":"降低","偏低":"降低","减少":"降低","降低":"降低","下降":"降低","异常":"异常","延长":"延长"]
                    if let direction=dirs[tail] { target=rule.target+direction }
                }
            } else if n==source { target=rule.target }
            if let target {
                let isL3=rule.tier=="L3", isTrend=rule.tier=="trend"
                let warning=isL3 ? ClinicalWarning(type:ClinicalWarningType(rawValue:rule.warningType ?? "") ?? .ambiguous,messageZh:rule.note):nil
                let tn=ClinicalLinguistics.normalize(target)
                var ids=reader.table.ids("n:"+tn)
                let partial = ids.isEmpty && !isL3
                if partial { ids=containCandidates(tn).filter{term($0).map{Self.containsTerm(ClinicalLinguistics.normalize($0.zh),tn)} ?? false} }
                offer(ids,isL3 ? 78:partial ? 88:rule.tier=="L1" ? 92:91,.c2,isL3 ? rule.note : "同义匹配 · \(target)",warning,investigations:rule.investigations==true || isTrend)
            }
        }
        if plan.core != plan.normalized && !plan.core.isEmpty {
            let exact=reader.table.ids("n:"+plan.core)
            offer(exact,89,.c3,"已去除修饰语「\(plan.removedModifiers.joined(separator:"、"))」")
            if exact.isEmpty {
                let covered=containCandidates(plan.core).prefix(150).filter { id in
                    guard let t=term(id) else { return false }
                    return [t.zh,t.en].filter{!$0.isEmpty}.contains { name in
                        let normalized=ClinicalLinguistics.normalize(name)
                        return Self.containsTerm(normalized,plan.core) || (normalized.count>=3 && Self.containsTerm(plan.core,normalized)) || (abs(normalized.count-plan.core.count)<=1 && Self.spellingDistance(normalized, plan.core) == 1)
                    }
                }
                offer(Array(covered),85,.c3,"已去除修饰语「\(plan.removedModifiers.joined(separator:"、"))」；近似术语匹配")
            }
        }
        let chinese=n.unicodeScalars.contains{(0x3400...0x9fff).contains($0.value)}
        if !chinese && n.count>=2 {
            offer(reader.table.ids("pf:"+n),86,.c4,"中文全拼匹配")
            offer(reader.table.ids("pi:"+n),80,.c4,"中文拼音首字母匹配")
            if n.count>=3 { offer(reader.table.prefixedIDs("pi:"+n),80,.c4,"中文拼音首字母前缀匹配") }
            if n.count>=4 { offer(reader.table.ids("px:"+PinyinIndex.fuzzy(n)),82,.c4,"中文模糊音匹配") }
        } else if chinese {
            let py=PinyinIndex.keys(n)
            let possible=Set(py.full.flatMap{reader.table.ids("pf:"+$0)}+py.fuzzy.flatMap{reader.table.ids("px:"+$0)})
            let ids=possible.filter{ id in
                guard let t=term(id) else { return false }
                let aliases=ClinicalLinguistics.rules.filter{$0.tier=="L1" && $0.target==t.zh}.map(\.source)
                return ([t.zh]+aliases).contains{ !Set($0).intersection(Set(n)).isEmpty && abs($0.count-n.count)<=1 && ClinicalLinguistics.distance($0,n)<=max(1,n.count/3) }
            }
            offer(Array(ids),85,.c4,"同音或音近字候选")
        }
        let hasStrong=hits.values.contains{$0.matchChannel.rawValue<=4}
        if !hasStrong && n.count>2 && n.count<=64 {
            let chars=Array(n)
            for i in 0..<(chars.count-1) { var swapped=chars;swapped.swapAt(i,i+1);offer(reader.table.ids("n:"+String(swapped)),81,.c6,"近似拼写") }
        }
        let variants = chinese && (3...64).contains(n.count) ? [n] + ClinicalLinguistics.trendVariants(n) : []
        let candidates=containCandidates(n)
        let qgrams=ClinicalLinguistics.grams(n)
        let weights=Dictionary(uniqueKeysWithValues:qgrams.map{($0,log(Double(reader.count+1)/Double(Int(reader.table.ids("idf:"+$0).first ?? 0)+1)))})
        for id in candidates.prefix(hasStrong ? 100:350) {
            guard let t=term(id) else { continue }
            let names=[ClinicalLinguistics.normalize(t.zh),ClinicalLinguistics.normalize(t.en)].filter{!$0.isEmpty}
            if let score = variants.compactMap({ Self.coverage($0, in:t.zh) }).max() {
                offer([id],score,.c5,"近似术语匹配",kind:.approximate)
            } else if names.contains(where:{Self.containsTerm($0,n) || ($0.count>=2 && Self.containsTerm(n,$0))}) {
                let overlap=qgrams.reduce(0.0) { sum,g in sum + (t.zh.contains(g) ? (weights[g] ?? 0):0) }
                offer([id],min(84,78+Int(overlap/5)),.c5,"部分词义匹配")
            } else if !hasStrong && n.count<=64 {
                let distances=names.filter{abs($0.count-n.count)<=2}.compactMap{Self.spellingDistance($0, n)}
                if let distance=distances.min(),distance<=max(1,min(3,n.count/5)) { offer([id],84-distance*3,.c6,"近似拼写匹配") }
            }
        }
        if query.count>=3 && query.count<8 && query.utf8.allSatisfy({(48...57).contains($0)}) {
            var matches=[UInt32]()
            for i in 0..<reader.count where String(reader.value(0,i)).contains(query) {
                matches.append(UInt32(i));if matches.count>=500 { break }
            }
            offer(matches,80,.c5,"代码前缀或片段匹配")
        }
        // Preserve L3 caution across retrieval channels. A partial match should not
        // outrank the explicit, review-only target merely because it lacks a warning.
        // Equal coverage can describe different concepts. Keep the largest official
        // homonym group together first, without assigning it higher confidence.
        var groupSizes = [String:Int]()
        for hit in hits.values where hit.term.current && hit.term.level == .llt && hit.matchChannel == .c5 {
            groupSizes[hit.term.zh,default:0] += 1
        }
        let sorted=hits.values.map { hit -> SearchHit in
            let warning = cautions[hit.term.id]
            let weaker = !cautions.isEmpty && hit.matchChannel.rawValue > MatchChannel.c2.rawValue
            guard warning != nil || weaker else { return hit }
            return SearchHit(reasonKind:hit.reasonKind,literalSelection:nil,term:hit.term,score:min(hit.score,warning != nil ? 78:77),matchChannel:hit.matchChannel,
                matchLabelZh:hit.matchLabelZh,explanationZh:hit.explanationZh,primarySOC:hit.primarySOC,
                clinicalWarning:warning ?? hit.clinicalWarning,isEligibleForExactBatchAccept:false)
        }.sorted {
            if $0.score != $1.score { return $0.score>$1.score }
            if $0.matchChannel != $1.matchChannel { return $0.matchChannel.rawValue<$1.matchChannel.rawValue }
            if $0.term.level != $1.term.level { return $0.term.level.rawValue>$1.term.level.rawValue }
            if ($0.literalSelection != nil) != ($1.literalSelection != nil) {
                return $0.literalSelection != nil
            }
            if $0.matchChannel == .c5 {
                let a = groupSizes[$0.term.zh,default:0], b = groupSizes[$1.term.zh,default:0]
                if a != b { return a > b }
            }
            if !cautions.isEmpty && $0.matchChannel == .c2 {
                let lhs = $0.term.zh.commonPrefix(with:query).count
                let rhs = $1.term.zh.commonPrefix(with:query).count
                if lhs != rhs { return lhs > rhs }
            }
            let l=min(abs($0.term.zh.count-query.count),abs($0.term.en.count-query.count)),r=min(abs($1.term.zh.count-query.count),abs($1.term.en.count-query.count))
            return l==r ? $0.term.code<$1.term.code:l<r
        }
        var results = Array(sorted.prefix(max(0,options.limit)))
        // The display limit must never hide a second current code for the leading name.
        if let top = results.first, !top.term.zh.isEmpty {
            results += sorted.dropFirst(results.count).filter {
                $0.term.level == .llt && $0.term.current && $0.term.zh == top.term.zh
            }
        }
        let compound=segments.isEmpty ? nil:CompoundAlert(segments:segments.map{ s in var o=options;o.limit=3;return CompoundSegment(text:s,candidates:search(s,options:o,split:false).hits)},reasonZh:"疑似复合事件")
        return SearchResponse(rawQuery:query,plan:plan,hits:results,compoundAlert:compound,smqs:options.includeSMQ ? reader.searchSMQ(query,includeNonCurrent:options.includeNonCurrent) : [])
    }
    static func negated(_ text:String) -> Bool {
        ["未见","否认","未发现","没有","无明显","不伴","未出现","no ","not ","without "].contains(where:text.lowercased().contains)
    }

    static func direction(_ text:String) -> Int {
        if ["升高","增高","上升","偏高","↑","increased"].contains(where:text.hasSuffix) { return 1 }
        if ["下降","降低","减低","偏低","↓","decreased"].contains(where:text.hasSuffix) { return -1 }
        return 0
    }

    // One changed Han character can identify a different site or condition.
    // Require phonetic evidence even after stripping modifiers. A swap differs at two positions.
    private static func spellingDistance(_ name: String, _ query: String) -> Int? {
        let distance = ClinicalLinguistics.distance(name, query)
        guard distance == 1, name.count == query.count else { return distance }
        let changes = zip(name, query).filter { $0 != $1 }
        guard changes.count == 1, let (a, b) = changes.first,
              a.unicodeScalars.first?.properties.isIdeographic == true,
              b.unicodeScalars.first?.properties.isIdeographic == true else { return distance }
        let readings = Set(PinyinIndex.keys(String(a)).fuzzy)
        return readings.isDisjoint(with: PinyinIndex.keys(String(b)).fuzzy) ? nil : distance
    }

    private static func coverage(_ query:String, in name:String) -> Int? {
        guard name.count > query.count, name.count <= 2 * query.count,
              name.last == query.last, direction(name) == direction(query) else { return nil }
        var remaining = query[...]
        for c in name where remaining.first == c { remaining.removeFirst() }
        guard remaining.isEmpty, !negated(query), !negated(name) else { return nil }
        return 75 + 10 * query.count / name.count + (name.first == query.first ? 2 : 0)
    }

    private func containCandidates(_ n:String)->[UInt32] {
        let keys=ClinicalLinguistics.grams(n).map { "g:"+$0 }.map { ($0,reader.table.postingCount(key:$0)) }.filter { $0.1>0 }.sorted { $0.1 < $1.1 }
        let lists=keys.prefix(3).map { reader.table.ids($0.0,offset:0,limit:5000) }
        var scores=[UInt32:Int]()
        for list in lists.prefix(3) { for id in list.prefix(5_000) { scores[id,default:0]+=1 } }
        return scores.keys.sorted { scores[$0]==scores[$1] ? $0<$1:scores[$0]!>scores[$1]! }
    }
    public func advanced(_ first:SearchCondition,_ second:SearchCondition,operation:BooleanOperator,options:SearchOptions=SearchOptions())->[MedDRATerm] {
        let needles = [first.text:ClinicalLinguistics.normalize(first.text,ignoreDiacritics:options.ignoreDiacritics)].merging([second.text:ClinicalLinguistics.normalize(second.text,ignoreDiacritics:options.ignoreDiacritics)]) { a,_ in a }
        func matches(_ term:MedDRATerm,_ condition:SearchCondition)->Bool {
            let needle=needles[condition.text]!
            return [term.zh,term.en,String(term.code)].contains{ raw in
                let name=ClinicalLinguistics.normalize(raw,ignoreDiacritics:options.ignoreDiacritics)
                switch condition.operation { case .contains:return name.contains(needle);case .exact:return name==needle;case .begins:return name.hasPrefix(needle);case .ends:return name.hasSuffix(needle) }
            }
        }
        func candidates(_ condition:SearchCondition)->Set<UInt32> {
            let n=ClinicalLinguistics.normalize(condition.text)
            if n.count<2 || n.utf8.allSatisfy({(48...57).contains($0)}) { return Set((0..<reader.count).map(UInt32.init)) }
            if condition.operation == .exact { return Set(reader.table.ids("n:"+n)) }
            let lists=ClinicalLinguistics.grams(n).map{reader.table.ids("g:"+$0)}.sorted{$0.count<$1.count}
            guard let first=lists.first else { return [] }
            var ids=Set(first)
            for list in lists.dropFirst().prefix(3) { ids.formIntersection(list) }
            return ids
        }
        let conditions = [first,second].filter { needles[$0.text]?.isEmpty == false }
        guard let primary=conditions.first else { return [] }
        var ids=candidates(primary)
        if conditions.count==2 && operation == .or { ids.formUnion(candidates(second)) }
        var result=[MedDRATerm]()
        for i in ids.sorted() {
            guard let t=reader.term(at:Int(i)),allowed(t,options) else { continue }
            let a=matches(t,primary)
            if conditions.count == 2 {
                let b=matches(t,second)
                guard operation == .and ? a && b:operation == .or ? a || b:a && !b else { continue }
            } else if !a { continue }
            result.append(t)
            if result.count >= max(0,options.limit) { break }
        }
        return Array(result.prefix(max(0,options.limit)))
    }
}
