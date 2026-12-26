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
        struct Answer: Decodable { let type: String, noul: Double }
        let answers: [String: Answer]
    }

    static func body(_ items: [JudgeItem]) throws -> Data {
        guard (1...16).contains(items.count) else { throw LLMClient.Failure.invalid }
        var records = [[String:String]](), questions = [String:Any]()
        for (index, item) in items.enumerated() {
            guard let candidate = item.candidates.first, !item.term.isEmpty,
                  sanitizedVerbatim(item.term) == item.term else { throw LLMClient.Failure.invalid }
            let id = "M\(index + 1)", text = item.term, domain = item.domain.rawValue
            records.append(["id": id, "domain": domain, "verbatim": text,
                            "candidate_llt": candidate.name, "candidate_pt": candidate.pt])
            questions[id + "_valid"] = [
                "type": "noul",
                "instructions": "记录 \(id)：临床原话「\(text)」(\(domain)) 与唯一候选 LLT「\(candidate.name)」所属 PT「\(candidate.pt)」是否医学完全等价且无遗漏/否定/过度诊断？若含多个独立事件需拆分则必判 false。",
                "criteria": ["true": "单一完整医学等价，可直接通过编码",
                             "false": "否定/正常检查/过度诊断/不匹配/或含多个独立症状需拆分"]
            ] as [String:Any]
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

    static func decode(_ data: Data, items: [JudgeItem]) throws -> [Judgement] {
        let answers = try JSONDecoder().decode(Reply.self, from: data).answers
        guard answers.count == 2 * items.count else { throw LLMClient.Failure.invalid }
        return try items.enumerated().map { index, item in
            let prefix = "M\(index + 1)_"
            guard let valid = answers[prefix + "valid"], let split = answers[prefix + "split"],
                  valid.type == "noul", split.type == "noul", (0...1).contains(valid.noul),
                  (0...1).contains(split.noul), let candidate = item.candidates.first else { throw LLMClient.Failure.invalid }
            return Judgement(id: item.id, scores: [candidate.code:valid.noul], confidence: valid.noul,
                             margin: valid.noul - split.noul,
                             advice: valid.noul >= 0.90 && split.noul <= 0.10 ? .accept : .review)
        }
    }

    public func judge(_ items: [JudgeItem]) async throws -> [Judgement] {
        guard !key.isEmpty else { throw LLMClient.Failure.unavailable }
        var request = URLRequest(url: EndpointID.dgx.url()!.appendingPathComponent("systemone"), timeoutInterval: 75)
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
