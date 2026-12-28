#if INTERNAL_DGX
import Foundation

/// Only packet-local identifiers cross this boundary. No project, row, document or subject fields.
public struct Clef2Stage1Judge: Stage1CandidateJudge {
    private let key: String
    private let protocolClasses: [AnyClass]?
    private static let permits = InferencePermits(limit: 2)
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    init(key: String, protocolClasses: [AnyClass]? = nil) {
        self.key = key
        self.protocolClasses = protocolClasses
    }

    private struct Reply: Decodable {
        struct Answer: Decodable {
            let type: String
            let noul, confidence: Double?
            let choice: String?
            let probabilities: [String:Double]?
        }
        let answers: [String: Answer]
    }

    /// Search order is stable. Use current PT codes across the whole recall pool, not name equality.
    static func representatives(_ pool: [Candidate], reader: Mdx2Reader) -> [Candidate] {
        var seen = Set<UInt32>(), options = [Candidate]()
        for candidate in pool {
            guard let (_,pt,_) = try? CodingSession.validatedCodes(llt:candidate.code, pt:nil, reader:reader),
                  seen.insert(pt.code).inserted else { continue }
            options.append(candidate)
            if options.count == 5 { break }
        }
        return options
    }

    static func body(_ items: [JudgeItem]) throws -> Data {
        guard (1...16).contains(items.count) else { throw LLMClient.Failure.invalid }
        var records = [[String:String]](), questions = [String:Any]()
        for (index, item) in items.enumerated() {
            guard let candidate = item.candidates.first, !item.term.isEmpty,
                  sanitizedVerbatim(item.term) == item.term else { throw LLMClient.Failure.invalid }
            let id = "M\(index + 1)", text = item.term, domain = item.domain.rawValue
            records.append(["id": id, "domain": domain, "verbatim": text])
            if item.candidates.count == 1 {
                questions[id + "_valid"] = [
                    "type": "noul",
                    "instructions": "记录 \(id)：临床原话「\(text)」(\(domain)) 与唯一候选 LLT「\(candidate.name)」所属 PT「\(candidate.pt)」是否医学完全等价且无遗漏/否定/过度诊断？若含多个独立事件需拆分则必判 false。",
                    "criteria": ["true": "单一完整医学等价，可直接通过编码",
                                 "false": "否定/正常检查/过度诊断/不匹配/或含多个独立症状需拆分"]
                ] as [String:Any]
            } else {
                var options = ["NONE":"没有完全等价的单一候选，含否定、复合、遗漏或推断"]
                for (key, term) in zip(labels, item.candidates) {
                    options[key] = "LLT \(term.name)（PT \(term.pt)）"
                }
                questions[id + "_choice"] = [
                    "type": "choice",
                    "instructions": "记录 \(id)：为原话「\(text)」(\(domain)) 选择完全等价的一个 LLT。保留部位、方向、程度与术后状态，不推断诊断。否定、多事件、缺乏依据或不确定选 NONE。",
                    "criteria": options
                ] as [String:Any]
            }
            questions[id + "_split"] = [
                "type": "noul",
                "instructions": "记录 \(id)：原话「\(text)」是否包含两个及以上需要拆分为多个独立 MedDRA PT 的并列症状/事件？",
                "criteria": ["true": "包含多个独立症状或事件，需拆项", "false": "仅单一事件/诊断/操作"]
            ] as [String:Any]
        }
        let state: [String:Any] = ["task": "MedDRA临床编码初筛校验", "records": records]
        // Even a byte per token leaves room for the gateway's framing.
        let data = try JSONSerialization.data(withJSONObject: ["model":"clef-2", "state":state, "questions":questions],
                                              options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= 15_360 else { throw LLMClient.Failure.tooLarge }
        return data
    }

    private static let labels = ["A","B","C","D","E"]

    static func decode(_ data: Data, items: [JudgeItem]) throws -> [Judgement] {
        guard BatchScheduler.duplicateIDs(data)?.isEmpty == true else { throw LLMClient.Failure.invalid }
        let answers = try JSONDecoder().decode(Reply.self, from: data).answers
        guard answers.count == 2 * items.count else { throw LLMClient.Failure.invalid }
        return try items.enumerated().map { index, item in
            let prefix = "M\(index + 1)_"
            guard let split = answers[prefix+"split"], split.type == "noul",
                  let p = split.noul, (0...1).contains(p), let first = item.candidates.first
            else { throw LLMClient.Failure.invalid }
            if item.candidates.count == 1 {
                guard let valid = answers[prefix+"valid"], valid.type == "noul",
                      let score = valid.noul, (0...1).contains(score) else { throw LLMClient.Failure.invalid }
                return Judgement(id:item.id, scores:[first.code:score], confidence:score, margin:0,
                                 advice:score >= 0.90 && p <= 0.10 ? .accept : .review, split:p)
            }
            let options = zip(labels,item.candidates).map { ($0,$1.code) }
            guard let answer = answers[prefix+"choice"], answer.type == "choice",
                  let winner = answer.choice, let score = answer.confidence, let probs = answer.probabilities,
                  Set(probs.keys) == Set(options.map(\.0) + ["NONE"]), probs[winner] == score,
                  probs.values.allSatisfy({ (0...1).contains($0) }), score == probs.values.max(),
                  abs(probs.values.reduce(0,+) - 1) <= 0.001,
                  Set(options.map(\.1)).count == options.count else { throw LLMClient.Failure.invalid }
            // Compare the returned decimal values (including NONE), without rounding a near miss up.
            let runnerUp = probs.values.sorted(by: >)[1]
            guard let top = Decimal(string:String(score)), let second = Decimal(string:String(runnerUp))
            else { throw LLMClient.Failure.invalid }
            let gap = top - second
            let pass = winner != "NONE" && score >= 0.90 && gap >= Decimal(80)/100 && p <= 0.10
            let scores = Dictionary(uniqueKeysWithValues:options.map { ($1,probs[$0]!) })
            return Judgement(id:item.id, scores:scores, confidence:score,
                             margin:NSDecimalNumber(decimal:gap).doubleValue, advice:pass ? .accept : .review, split:p)
        }
    }

    public func judge(_ items: [JudgeItem]) async throws -> [Judgement] {
        guard !key.isEmpty, let base = EndpointID.dgx.url() else { throw LLMClient.Failure.unavailable }
        var request = URLRequest(url: base.appendingPathComponent("systemone"), timeoutInterval: 75)
        request.httpMethod = "POST"
        request.httpBody = try Self.body(items)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 75
        if let protocolClasses { config.protocolClasses = protocolClasses }
        try await Self.permits.acquire(owner: UUID())
        defer { Task { await Self.permits.release() } }
        try Task.checkCancellation()
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 65_536 else {
            throw LLMClient.Failure.invalid
        }
        return try Self.decode(data, items: items)
    }
}
#endif
