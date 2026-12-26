import Foundation

public struct ClinicalRule: Codable, Sendable {
    public let source: String
    public let target: String
    public let tier: String
    public let warningType: String?
    public let note: String
    public let investigations: Bool?
}
public struct QueryPlan: Sendable {
    public let rawQuery: String
    public let normalized: String
    public let core: String
    public let removedModifiers: [String]
}
public enum ClinicalLinguistics {
    public static let rules: [ClinicalRule] = decode("lexicon_zh")
    static let normalizedRules = rules.map { ($0, normalize($0.source), normalize($0.target)) }
    static let spelling: [String: String] = decode("uk_us_spelling")
    static func decode<T: Decodable>(_ name: String) -> T {
        try! JSONDecoder().decode(T.self, from: Data(contentsOf: Bundle.module.url(forResource: name, withExtension: "json")!))
    }
    public static func normalize(_ raw: String, ignoreDiacritics: Bool = true) -> String {
        if raw.utf8.allSatisfy({ $0 < 128 }) { return raw.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        if raw.unicodeScalars.allSatisfy({ (0x3400...0x9fff).contains($0.value) }) { return raw }
        var s = raw.precomposedStringWithCompatibilityMapping.lowercased()
        if ignoreDiacritics { s = s.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
        for (a,b) in [("α","alpha"),("β","beta"),("γ","gamma"),("δ","delta"),("⬆","↑"),("⬇","↓")] { s = s.replacingOccurrences(of:a,with:b) }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    public static func englishKey(_ raw: String) -> String {
        englishKeyNormalized(normalize(raw))
    }
    static func englishKeyNormalized(_ normalized:String)->String {
        let tokens = normalized.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return tokens.map { token in
            var s = token
            s = spelling[s] ?? s
            if s.count > 4 && s.hasSuffix("ies") { s = String(s.dropLast(3)) + "y" }
            else if s.count > 3 && s.hasSuffix("s") && !s.hasSuffix("ss") && !s.hasSuffix("is") { s.removeLast() }
            return spelling[s] ?? s
        }.sorted().joined(separator: " ")
    }
    public static func grams(_ text: String) -> [String] {
        let chars = Array(text)
        guard chars.count > 1 else { return chars.map(String.init) }
        return Array(Set((0..<(chars.count-1)).map { String(chars[$0...($0+1)]) })).sorted()
    }
    private static let modifierRegex = try! NSRegularExpression(pattern: "给药后|用药后|服药后|注射后|输液后|术后|餐后|活动后|右侧|左侧|双侧|单侧|多发性|局限性|弥漫性|全身性|轻度|中度|重度|轻微|明显|显著|极度|[1-4一二三四]级|grade [1-4]|一过性|偶发|偶尔|反复|间断|持续性|持续|阵发性|亚急性|急性|慢性|复发性|新发|既往|夜间|晨起|[0-9]+(?:天|小时)")
    // Keep raw and normalized index keys stable. The extra forms are lookup-only.
    static func officialVariants(_ normalized: String) -> [String] {
        guard normalized.contains(where: { !$0.isASCII }), normalized.contains(where: { " -/".contains($0) }) else { return [] }
        var forms = [String]()
        let compact = normalized.replacingOccurrences(of: #"(?<=[a-z0-9/\-]) +(?=[一-鿿])|(?<=[一-鿿]) +(?=[a-z0-9/\-])"#, with:"", options:.regularExpression)
        if compact != normalized { forms.append(compact) }
        if compact.contains("-") {
            let spaced = compact.replacingOccurrences(of: #"-(?=[一-鿿])"#, with:"- ", options:.regularExpression)
            if spaced != compact && spaced != normalized { forms.append(spaced) }
        }
        if compact.contains("比值") && compact.contains("/") {
            forms.append(compact.replacingOccurrences(of: #"(?<=[一-鿿])/(?=[一-鿿])"#, with:"", options:.regularExpression))
        }
        return forms.filter { $0 != normalized }
    }
    static func trendVariants(_ text: String) -> [String] {
        let variants = ["下降":["降低"], "减低":["降低"], "降低":["下降","减低"], "偏低":["降低"],
                        "上升":["升高"], "增高":["升高"], "升高":["上升","增高"], "偏高":["升高"]]
        guard let range = text.range(of:"下降|减低|降低|偏低|上升|增高|升高|偏高",options:.regularExpression) else { return [] }
        return (variants[String(text[range])] ?? []).map { text.replacingCharacters(in:range,with:$0) }
    }
    private static let compoundRegex = try! NSRegularExpression(pattern: #"伴有|伴随|合并|以及|并且|[、+;；]|(?<=[一-鿿]{2})\s*/\s*(?![一-鿿]+比值)(?=[一-鿿]{2})"#)
    private static let conjunction = try! NSRegularExpression(pattern: #"(?i)\s+(?:and|&)\s+|[，,伴及和与]|并(?!发症)"#)
    private static let indicators = Set(rules.filter { $0.investigations == true }.map { $0.source.uppercased() })
    public static func plan(_ raw: String, ignoreDiacritics: Bool = true) -> QueryPlan {
        let n = normalize(raw, ignoreDiacritics:ignoreDiacritics)
        let regex = modifierRegex
        let ns = n as NSString
        let matches = regex.matches(in: n, range: NSRange(location: 0,length: ns.length))
        let removed = matches.map { ns.substring(with: $0.range) }
        let core = regex.stringByReplacingMatches(in:n, range:NSRange(location:0,length:ns.length),withTemplate:"").trimmingCharacters(in:.whitespaces)
        return QueryPlan(rawQuery:raw, normalized:n, core:core, removedModifiers:removed)
    }
    private static let known = ["恶心呕吐":["恶心","呕吐"],"头晕乏力":["头晕","乏力"],"腹痛腹泻":["腹痛","腹泻"],"发热咳嗽":["发热","咳嗽"],"胸闷气短":["胸闷","呼吸困难"],"畏寒发热":["畏寒","发热"],"注射部位红肿硬结":["注射部位红斑","注射部位肿胀","注射部位硬结"]]
    private static func parts(_ text: String, by regex: NSRegularExpression) -> [String] {
        regex.stringByReplacingMatches(in:text,range:NSRange(text.startIndex...,in:text),withTemplate:"\n")
            .components(separatedBy:"\n").map { $0.trimmingCharacters(in:.whitespaces) }.filter { $0.contains(where: \.isLetter) }
    }
    public static func compoundSegments(_ text: String) -> [String] {
        if let parts = known[text] { return parts }
        if let trend = ["升高","降低","下降","增高","减低","上升"].first(where:text.hasSuffix) {
            let bases = text.dropLast(trend.count).split(whereSeparator: { "/／、及和".contains($0) }).map { $0.trimmingCharacters(in:.whitespaces) }
            if (2...6).contains(bases.count), bases.allSatisfy({ indicators.contains($0.uppercased()) }),
               !indicators.contains(bases.joined(separator:"/").uppercased()) {
                return bases.map { $0 + trend }
            }
        }
        let split = parts(text,by:compoundRegex)
        return (2...6).contains(split.count) ? split : []
    }
    static func compoundSegments(_ text: String, reader: Mdx2Reader) -> [String] {
        func current(_ value: String) -> Bool {
            let n = normalize(value)
            return ([n] + officialVariants(n)).contains { key in
                reader.table.ids("n:"+key).contains { id in
                    guard let term=reader.term(at:Int(id)) else { return false }
                    return term.current && (term.level == .llt || term.level == .pt)
                }
            }
        }
        func split(_ value: String, depth: Int) -> [String] {
            guard depth < 6, !current(value) else { return [] }
            var segments = compoundSegments(value)
            let needsEvidence = segments.isEmpty
            if needsEvidence { segments = parts(value,by:conjunction) }
            guard (2...6).contains(segments.count) else { return [] }
            var result = [String]()
            for segment in segments {
                let children = split(segment,depth:depth+1)
                if children.isEmpty {
                    if needsEvidence && !current(segment) { return [] }
                    result.append(segment)
                } else { result += children }
            }
            return result.count <= 6 ? result : []
        }
        return split(text,depth:0)
    }
    /// Unrestricted Damerau-Levenshtein, including repeated edits after transposition.
    public static func distance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs), b = Array(rhs), m = a.count, n = b.count
        if m == 0 { return n }; if n == 0 { return m }
        let inf = m+n
        var d = Array(repeating:0,count:(m+2)*(n+2)), last = [Character:Int]()
        d[(0)*(n+2)+(0)] = inf
        for i in 0...m { d[(i+1)*(n+2)+(0)]=inf; d[(i+1)*(n+2)+(1)]=i }
        for j in 0...n { d[(0)*(n+2)+(j+1)]=inf; d[(1)*(n+2)+(j+1)]=j }
        for i in 1...m {
            var db = 0
            for j in 1...n {
                let i1 = last[b[j-1]] ?? 0, j1 = db
                let cost = a[i-1] == b[j-1] ? 0 : 1
                if cost == 0 { db=j }
                d[(i+1)*(n+2)+(j+1)] = min(d[(i)*(n+2)+(j)]+cost,d[(i+1)*(n+2)+(j)]+1,d[(i)*(n+2)+(j+1)]+1,d[(i1)*(n+2)+(j1)]+(i-i1-1)+1+(j-j1-1))
            }
            last[a[i-1]]=i
        }
        return d[(m+1)*(n+2)+(n+1)]
    }
}

extension ClinicalLinguistics {
    /// A valid dictionary path alone cannot establish an abnormal result or a more specific finding.
    static func preservesQualifiers(_ raw: String, llt: String, pt: String, english: [String],
                                    domain: CodingType = .other) -> Bool {
        let text = normalize(raw), names = ([llt,pt] + english).map { normalize($0) }
        // Match temporal qualifiers separately from anatomical posterior / direction words.
        let candidate = names.joined(separator: " ")
        func matches(_ string: String, _ pattern: String) -> Bool {
            string.range(of:pattern, options:.regularExpression) != nil
        }
        let post = #"术后|产后|餐后|用药后|感染后|创伤后|[\p{Han}]后(?!部|方|壁|侧|段|叶|路|缘|区|背|肢|颅|腹膜|移|倾|屈|退|果|遗|续|牙|角|门|根|庭|囊|鼻|咽|颈|枕|正中|静脉|动脉)[\p{Han}]|\bpost(?:[-‐‑ ]|herpetic|operative|partum|prandial|infect|trauma|procedur|surg|vaccin)"#
        if matches(candidate,post) && !matches(text,post + #"|后(?:$|[，。 、])|之后|以后|\bafter\b|\bfollowing\b"#) { return false }
        let ratio = #"千分率|‰|比值|比率|比例|百分比|百分率|%|\b(?:ratio|percentage|percent|fraction)\b"#
        if matches(text,ratio) && matches(candidate,#"计数|\bcounts?\b"#) && !matches(candidate,ratio) { return false }
        let anatomy = #"皮肤|皮下|表皮|真皮|眼|耳|鼻|喉|口腔|牙|舌|咽|肺|气道|气管|心|肝|胆|脾|肾|胃|肠|食管|胰|子宫|宫颈|卵巢|阴道|前列腺|膀胱|尿道|甲状腺|甲状旁腺|睾丸|乳房|乳腺|骨|关节|脊柱|血管|动脉|静脉|脑|颅|神经|淋巴|头部|面部|颈部|胸|腹|四肢|手部|足部|\b(?:skin|cutaneous|dermal|eye|ocular|ear|nasal|throat|oral|lung|pulmonary|bronchial|airway|heart|cardiac|liver|hepatic|kidney|renal|gastric|intestinal|uterine|prostate|bone|joint|vascular|brain|cerebral|thyroid|breast|lymph node)\b"#
        // A specific LLT may have a generic PT (or vice versa). Check both before withholding a match.
        let genericLesion = #"^(?:结节|肿块|包块|肿物|囊肿|钙化灶?|积液|息肉|溃疡|占位(?:性病变)?|病变|病损|出血|炎症|肿瘤|增生|肥大|萎缩|梗死|狭窄|扩张|穿孔|裂伤|水肿|nodule|mass|cyst|calcification|effusion|polyp|ulcer|lesion|ha?emorrhage|inflammation|tumou?r|hyperplasia|hypertrophy|atrophy|infarction|stenosis|dilatation|perforation|laceration|oedema|edema)$"#
        if names.contains(where: { matches($0,genericLesion) }),
           matches(text,anatomy), !matches(candidate,anatomy) { return false }
        if domain == .pr || domain == .procedure ||
            matches(text,#"术|治疗|操作|冷冻|切除|修复|置入|消融|穿刺|注射|放疗|化疗|理疗|照射|移植|活检|引流|缝合|\b(?:therapy|treatment|surgery|procedure|cryotherapy)\b"#) {
            if !matches(text,anatomy) && matches(candidate,anatomy) { return false }
        }
        let direction = SearchEngine.direction(text)
        if direction != 0 {
            let directions = names.map(SearchEngine.direction)
            guard !directions.contains(-direction), directions.contains(direction),
                  !llt.contains("阳性"), !llt.contains("阴性") else { return false }
        }
        guard !text.hasPrefix("无"), !text.contains("术后无") else { return false }
        for qualifier in ["术后","加重","阳性","阴性","左侧","右侧","双侧","绝对计数","百分比"] {
            if text.contains(qualifier) && !llt.contains(qualifier) && !pt.contains(qualifier) { return false }
        }
        if llt.contains("绝对计数") && !text.contains("绝对") && !text.contains("#") { return false }
        if llt.contains("百分比") && !text.contains("百分") && !text.contains("%") { return false }
        return true
    }
}
