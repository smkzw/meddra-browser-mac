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
    private static let compoundRegex = try! NSRegularExpression(pattern: #"伴有|伴随|合并|以及|并且|[、+;；]|(?<=[一-鿿]{2})\s*/\s*(?=[一-鿿]{2})"#)
    public static func plan(_ raw: String, ignoreDiacritics: Bool = true) -> QueryPlan {
        let n = normalize(raw, ignoreDiacritics:ignoreDiacritics)
        let regex = modifierRegex
        let ns = n as NSString
        let matches = regex.matches(in: n, range: NSRange(location: 0,length: ns.length))
        let removed = matches.map { ns.substring(with: $0.range) }
        let core = regex.stringByReplacingMatches(in:n, range:NSRange(location:0,length:ns.length),withTemplate:"").trimmingCharacters(in:.whitespaces)
        return QueryPlan(rawQuery:raw, normalized:n, core:core, removedModifiers:removed)
    }
    public static func compoundSegments(_ text: String) -> [String] {
        let known = ["恶心呕吐":["恶心","呕吐"],"头晕乏力":["头晕","乏力"],"腹痛腹泻":["腹痛","腹泻"],"发热咳嗽":["发热","咳嗽"],"胸闷气短":["胸闷","呼吸困难"],"畏寒发热":["畏寒","发热"],"注射部位红肿硬结":["注射部位红斑","注射部位肿胀","注射部位硬结"]]
        if let parts = known[text] { return parts }
        let regex = compoundRegex
        let ns = text as NSString
        let split = regex.stringByReplacingMatches(in:text,range:NSRange(location:0,length:ns.length),withTemplate:"\n").components(separatedBy:"\n").map { $0.trimmingCharacters(in:.whitespaces) }.filter { $0.contains(where: \.isLetter) }
        return split.count > 1 ? split : []
    }
    static func compoundSegments(_ text: String, reader: Mdx2Reader) -> [String] {
        func current(_ value: String) -> Bool {
            reader.table.ids("raw:"+value).contains { id in
                guard let term=reader.term(at:Int(id)) else { return false }
                return term.current && (term.level == .llt || term.level == .pt)
            }
        }
        guard !current(text) else { return [] }
        let parts = compoundSegments(text)
        if !parts.isEmpty { return parts }
        // A single character may be part of a term. Require independent dictionary evidence.
        let pair = text.split(maxSplits:1, whereSeparator:{ "伴及和与".contains($0) }).map { $0.trimmingCharacters(in:.whitespaces) }
        return pair.count == 2 && pair.allSatisfy({ $0.count >= 2 && current($0) }) ? pair : []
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
