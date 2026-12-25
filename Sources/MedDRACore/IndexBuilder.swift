import Foundation

enum IndexBuilder {
    static func build(release: MedDRARelease, terms: [MedDRATerm], progress: (BuildProgress) -> Void) throws -> Data {
        var lists = [String:[UInt32]](), text = [String:Data]()
        let lookup = Dictionary(uniqueKeysWithValues: terms.enumerated().map { ($0.element.id, UInt32($0.offset)) })
        func add(_ key: String, _ id: UInt32) { lists[key,default:[]].append(id) }
        func put(_ key: String, _ value: String) { text[key] = Data(value.utf8) }
        for (i,t) in terms.enumerated() {
            if i % 1024 == 0 { try Task.checkCancellation() }
            let id = UInt32(i)
            var chineseGrams:[String]?
            for name in [t.zh,t.en] where !name.isEmpty {
                add("raw:"+name,id)
                let n = ClinicalLinguistics.normalize(name)
                add("n:"+n,id)
                let grams=ClinicalLinguistics.grams(n)
                if name == t.zh && n == t.zh { chineseGrams=grams }
                for g in grams { add("g:"+g,id) }
                if name == t.en {
                    let uk = ClinicalLinguistics.englishKeyNormalized(n)
                    add("uk:"+uk,id)
                    for token in Set(uk.split(separator:" ").map(String.init)) { add("word:"+token,id) }
                }
            }
            if !t.zh.isEmpty {
                let p = PinyinIndex.keys(t.zh)
                p.full.forEach { add("pf:"+$0,id) }; p.initials.forEach { add("pi:"+$0,id) }; p.fuzzy.forEach { add("px:"+$0,id) }
                for g in chineseGrams ?? ClinicalLinguistics.grams(t.zh) { add("idf:"+g,id) }
            }
            if t.level == .llt, let parent = lookup["3:\(t.parentPT)"] { add("down:\(parent)",id) }
        }
        for rule in ClinicalLinguistics.rules where rule.tier=="L1" {
            let ids=lists["n:"+ClinicalLinguistics.normalize(rule.target)] ?? []
            let p=PinyinIndex.keys(rule.source)
            for id in ids { p.full.forEach{add("pf:"+$0,id)};p.initials.forEach{add("pi:"+$0,id)};p.fuzzy.forEach{add("px:"+$0,id)} }
        }
        progress(BuildProgress(stage:"建立临床检索倒排",fraction:0.82))
        let base = release.directories["en"] ?? release.directories["zh"]!
        for (level,file) in ["soc_hlgt","hlgt_hlt","hlt_pt"].enumerated() {
            let url = base.appendingPathComponent(file+".asc")
            for f in try Mdx2Builder.asciiRows(url) where f.count >= 2 {
                guard let a=lookup["\(level):\(f[0])"],let b=lookup["\(level+1):\(f[1])"] else { throw MedDRAError.invalidSource("层级关系引用不存在的术语") };add("down:\(a)",b)
            }
        }
        let orderURL=base.appendingPathComponent("intl_ord.asc")
        if FileManager.default.fileExists(atPath:orderURL.path) {
            let rows=try Mdx2Builder.asciiRows(orderURL).filter{$0.count>=2}.sorted{(Int($0[0]) ?? 0)<(Int($1[0]) ?? 0)}
            var seen=Set<UInt32>()
            lists["roots"] = try rows.map { row in
                guard let id=lookup["0:\(row[1])"], seen.insert(id).inserted else {
                    throw MedDRAError.invalidSource("intl_ord.asc 中的 SOC 代码重复或不存在：\(row[1])")
                }
                return id
            }
        } else { lists["roots"] = terms.enumerated().filter{$0.element.level == .soc}.map{UInt32($0.offset)} }
        for f in try Mdx2Builder.asciiRows(base.appendingPathComponent("mdhier.asc")) where f.count>11 {
            let path=[UInt32(f[0]) ?? 0,UInt32(f[1]) ?? 0,UInt32(f[2]) ?? 0,UInt32(f[3]) ?? 0,f[11]=="Y" ? 1:0]
            for (level,code) in [(3,f[0]),(2,f[1]),(1,f[2]),(0,f[3])] { lists["path:\(level):\(code)",default:[]] += path }
        }
        for (lang,folder) in release.directories.sorted(by:{$0.key<$1.key}) {
            for f in try Mdx2Builder.asciiRows(folder.appendingPathComponent("soc.asc")) where f.count>2 { put("soc:\(f[0]):abbrev",f[2]) }
            let url=folder.appendingPathComponent("smq_list.asc")
            for f in try Mdx2Builder.asciiRows(url) where f.count>8 {
                guard let code=UInt32(f[0]) else { continue }
                add("smqs",code)
                for (key,col) in [("name",1),("description",3),("source",4),("note",5)] { put("sq:\(code):\(lang):\(key)",f[col]) }
                let normalized=ClinicalLinguistics.normalize(f[1]+" "+f[3])
                put("sq:\(code):\(lang):normalized",normalized)
                for g in ClinicalLinguistics.grams(normalized) { add("sg:"+g,code) }
                for (key,col) in [("level",2),("version",6),("status",7),("algorithm",8)] { put("sq:\(code):\(key)",f[col]) }
            }
        }
        let content=base.appendingPathComponent("smq_content.asc")
        if FileManager.default.fileExists(atPath:content.path) {
            for (i,f) in try Mdx2Builder.asciiRows(content).enumerated() {
                guard f.count>6 else { throw MedDRAError.invalidSource("SMQ 成员字段缺失") }
                guard let smq=UInt32(f[0]), let term=UInt32(f[1]),let level=UInt32(f[2]),let scope=UInt32(f[3]) else { throw MedDRAError.invalidSource("SMQ 成员格式无效") }
                let row=[smq,term,level,scope,UInt32(f[4].utf8.first ?? 65),UInt32(f[5]) ?? 0,UInt32(f[6].utf8.first ?? 73)]
                for c in row.indices { lists["mc:\(c)",default:[]].append(row[c]) }
                add("sm:\(smq)",UInt32(i)); add("sr:\(term)",UInt32(i))
            }
        }
        // Expand direct PT/LLT and ancestor-SMQ membership once at build time.
        // Store member-row IDs, preserving scope/category/status rather than collapsing them.
        let memberLevels = lists["mc:2"] ?? [], memberSMQs = lists["mc:0"] ?? []
        let memberStatus=lists["mc:6"] ?? [], memberCodes=lists["mc:1"] ?? []
        func active(_ id:UInt32)->Bool {
            let i=Int(id)
            guard memberStatus[i]==65, text["sq:\(memberSMQs[i]):status"] == Data("A".utf8) else { return false }
            if memberLevels[i]==0 { return text["sq:\(memberCodes[i]):status"] == Data("A".utf8) }
            if memberLevels[i]==5, let row=lookup["4:\(memberCodes[i])"] { return terms[Int(row)].current }
            return true
        }
        for t in terms where t.level == .pt || t.level == .llt {
          for currentOnly in [false,true] {
            if currentOnly && !t.current { continue }
            var ids = Set<UInt32>()
            func include(_ code: UInt32, _ level: UInt32) {
                for id in lists["sr:\(code)"] ?? [] where memberLevels[Int(id)] == level && (!currentOnly || active(id)) { ids.insert(id) }
            }
            if t.level == .llt { include(t.code,5); include(t.parentPT,4) }
            else {
                include(t.code,4)
                if let row = lookup[t.id] { for child in lists["down:\(row)"] ?? [] { include(terms[Int(child)].code,5) } }
            }
            var queue = Array(ids), cursor = 0
            while cursor < queue.count {
                let parent = memberSMQs[Int(queue[cursor])]; cursor += 1
                for id in lists["sr:\(parent)"] ?? [] where memberLevels[Int(id)] == 0 && (!currentOnly || active(id)) {
                    if ids.insert(id).inserted { queue.append(id) }
                }
            }
            if !ids.isEmpty { lists["membership:\(t.id)" + (currentOnly ? ":current":"")] = Array(ids) }
        }
        }
        var groups=[String:Set<String>]()
        for file in release.synonymFiles {
            for f in try Mdx2Builder.asciiRows(file) where f.count>=2 {
                let a=ClinicalLinguistics.normalize(f[0]),b=ClinicalLinguistics.normalize(f[1])
                groups[b,default:[]].formUnion([a,b])
            }
        }
        for canonical in groups.keys.sorted() {
            let names=groups[canonical]!.sorted()
            let ids=Array(Set(names.flatMap{lists["n:"+$0] ?? []})).sorted()
            for name in names { lists["alias:"+name,default:[]] += ids;put("syn:"+name,names.joined(separator:"\n")) }
        }
        let rootOrder = Dictionary(uniqueKeysWithValues: (lists["roots"] ?? []).enumerated().map { (terms[Int($0.element)].code, $0.offset) })
        for key in Array(lists.keys) where key.hasPrefix("path:") {
            let values = lists[key]!
            var records = Set<[UInt32]>()
            for i in stride(from: 0, to: values.count, by: 5) { records.insert(Array(values[i..<i+5])) }
            lists[key] = records.sorted { a,b in
                if a[4] != b[4] { return a[4] > b[4] }
                return (rootOrder[a[3]] ?? 999,a[2],a[1],a[0]) < (rootOrder[b[3]] ?? 999,b[2],b[1],b[0])
            }.flatMap { $0 }
        }
        for key in Array(lists.keys) where key.hasPrefix("down:") {
            let ordered = Array(Set(lists[key]!)).sorted()
            lists[key] = ordered
            lists[key + ":current"] = ordered.filter { terms[Int($0)].current }
        }
        for (key,ids) in lists {
            var bytes=Data()
            let ordered: [UInt32]
            if key.hasPrefix("path:") || key.hasPrefix("mc:") || key=="roots" { ordered=ids }
            else if ids.count<2 { ordered=ids }
            else { let sorted=ids.sorted();var unique=[UInt32]();unique.reserveCapacity(sorted.count);for id in sorted where unique.last != id { unique.append(id) };ordered=unique }
            if key.hasPrefix("idf:") { Mdx2Format.append(UInt32(ordered.count),to:&bytes) } else { ordered.forEach{Mdx2Format.append($0,to:&bytes)} }; text[key]=bytes
        }
        lists.removeAll(keepingCapacity:false)
        try Task.checkCancellation()
        progress(BuildProgress(stage:"写入映射倒排段",fraction:0.95))
        return MappedTable.encode(text)
    }
}
