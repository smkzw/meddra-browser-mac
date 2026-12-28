#if INTERNAL_DGX
import Foundation

/// Search hints only. Never substitute a hint for the verbatim or feed it to stage zero.
enum NarrativeRecall {
    static func phrases(_ raw: String) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = trimmed
        for pattern in [
            #"（[^（）]*）|\([^()]*\)"#,
            #"^(?:(?:既往有?|曾经?|患者|约|于|自|因|诊断为|确诊为|患有?|行|接受|有)|(?:19|20)\d{2}(?:年|[-./]\d{1,2}(?:[-./]\d{1,2})?)?(?:\d{1,2}月(?:\d{1,2}日)?)?|\d+(?:\.\d+)?(?:年|月|天|周)前|[\s，,：:])+"#,
            #"(?:的?病史|史|治疗|[，,。；;])+$"#
        ] {
            text = text.replacingOccurrences(of:pattern,with:"",options:.regularExpression)
        }
        var hints = [text]
        for separator in ["行","接受","诊断为","伴有","伴"] where text.contains(separator) {
            hints += text.components(separatedBy:separator).reversed()
        }
        var seen = Set([trimmed])
        return hints.map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
            .filter { $0.count >= 2 && seen.insert($0).inserted }
    }

    static func hits(_ raw: String, reader: Mdx2Reader) -> [SearchHit] {
        var options = SearchOptions()
        options.levels = [.llt]; options.includeSMQ = false; options.limit = 5
        let engine = SearchEngine(reader:reader)
        var hits = [SearchHit](), seen = Set<UInt32>()
        for hint in phrases(raw).prefix(5) {
            let response = engine.search(hint,options:options)
            guard response.compoundAlert == nil else { continue }
            for hit in response.hits where hit.term.current && seen.insert(hit.term.code).inserted {
                hits.append(hit)
                if hits.count == 5 { return hits }
            }
        }
        return hits
    }
}
#endif
