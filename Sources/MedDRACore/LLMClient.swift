import Foundation

public struct LLMPreset: Sendable, Equatable {
    public var name: String, baseURL: URL, model: String
    public init(name: String, baseURL: URL, model: String) {
        self.name = name
        self.baseURL = baseURL
        self.model = model
    }
    public static let cms = Self(
        name: "CMSSMK · GLM 5.3 Flash", baseURL: URL(string: "http://127.0.0.1:20128/v1")!, model: "glm-5.3-flash")
    public static let dgx = Self(
        name: "DGX · 千问 4", baseURL: URL(string: "https://spark-a321.tail623d86.ts.net/v1")!, model: "qwen")
    public static let studio = Self(
        name: "Mac Studio · 本机千问 4", baseURL: URL(string: "http://127.0.0.1:8002/v1")!,
        model: "mtplx-qwen4-35b-a3b-optimized-quality")
    public static let builtins = [cms, dgx, studio]
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

public struct AIRecommendation: Sendable {
    public let llt: MedDRATerm, confidence: Double
}

private struct ChatChunk: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable { let content: String? }
        let delta: Message?, message: Message?, finish_reason: String?
    }
    let choices: [Choice]
    let model: String?
}

private struct StreamBody {
    var content = "", model = "", truncated = false, done = false
    var line = Data(), event = Data()
    mutating func consume(_ data: Data) throws {
        if data == Data("[DONE]".utf8) {
            done = true
            return
        }
        let chunk = try JSONDecoder().decode(ChatChunk.self, from: data)
        if let name = chunk.model { model = name }
        guard let choice = chunk.choices.first else { return }
        content += choice.delta?.content ?? choice.message?.content ?? ""
        if ["length", "reasoning truncated", "max_tokens"].contains(choice.finish_reason) { truncated = true }
    }
    mutating func endLine() throws {
        defer { line.removeAll(keepingCapacity: true) }
        if line.isEmpty {
            if !event.isEmpty {
                try consume(event)
                event.removeAll(keepingCapacity: true)
            }
        } else if line.starts(with: "data:".utf8) {
            if !event.isEmpty { event.append(10) }
            let body = line.dropFirst(5)
            event.append(contentsOf: body.dropFirst(body.first == 32 ? 1 : 0))
        }
    }
}

public actor LLMClient {
    public enum Failure: Error { case unavailable, invalid, tooLarge, transient, paused }
    public nonisolated let enabled: Bool
    public nonisolated let preset: LLMPreset
    private let key: String, session: URLSession, concurrency: Int, backoff: UInt64
    private var active = 0, failures = 0, pausedUntil = Date.distantPast
    private var waiting = [(UUID, CheckedContinuation<Void, Error>)]()
    private var epoch = 0

    public init(
        enabled: Bool = false, preset: LLMPreset = .dgx, apiKey: String = "", concurrency: Int = 6,
        protocolClasses: [AnyClass]? = nil, backoffNanoseconds: UInt64 = 500_000_000
    ) {
        key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.enabled = enabled && !key.isEmpty
        self.preset = preset
        self.concurrency = max(1, concurrency)
        backoff = min(2_000_000_000, backoffNanoseconds)
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 180
        config.timeoutIntervalForResource = 210
        if let protocolClasses { config.protocolClasses = protocolClasses }
        session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }

    public static func cmsFromLocalEnvironment(enabled: Bool) -> LLMClient {
        LLMClient(enabled: enabled, preset: .cms, apiKey: localCMSKey() ?? "")
    }

    package static func localCMSKey() -> String? {
        let file = URL.homeDirectory.appending(path: ".omp/agent/.env")
        let lines = (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isNewline)
        let line = lines?.first { $0.hasPrefix("ZAI_ROUTER_API_KEY=") }
        let value = line?.dropFirst("ZAI_ROUTER_API_KEY=".count).trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        return value
    }

    private func acquire() async throws {
        try Task.checkCancellation()
        if active < concurrency {
            active += 1
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting.append((id, $0)) }
        } onCancel: {
            Task { await self.remove(id) }
        }
    }
    private func remove(_ id: UUID) {
        if let i = waiting.firstIndex(where: { $0.0 == id }) {
            waiting.remove(at: i).1.resume(throwing: CancellationError())
        }
    }
    private func release() {
        if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().1.resume() }
    }
    public func cancelAll() async {
        epoch &+= 1
        for (_, waiter) in waiting { waiter.resume(throwing: CancellationError()) }
        waiting.removeAll()
        for task in await session.allTasks { task.cancel() }
    }

    private func request(_ path: String, body: Data? = nil) throws -> URLRequest {
        let url = preset.baseURL
        guard enabled, !key.isEmpty, url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
            url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host))
        else { throw Failure.unavailable }
        var req = URLRequest(url: url.appending(path: path))
        req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        }
        return req
    }

    private func read(_ req: URLRequest, models: Bool = false) async throws -> StreamBody {
        let (bytes, response) = try await session.bytes(for: req)
        defer { bytes.task.cancel() }
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw Failure.invalid }
        if status == 429 || (500...599).contains(status) { throw Failure.transient }
        guard (200...299).contains(status) else { throw Failure.invalid }
        let sse = response.mimeType == "text/event-stream"
        var result = StreamBody()
        var count = 0
        var cr = false
        for try await b in bytes {
            count += 1
            guard count <= 2_097_152 else { throw Failure.tooLarge }
            if sse && (b == 10 || b == 13) {
                if !(cr && b == 10) { try result.endLine() }
                if result.done { break }
                cr = b == 13
            } else {
                result.line.append(b)
                cr = false
            }
        }
        if models { return result }
        if sse {
            try result.endLine()
            try result.endLine()
        } else {
            try result.consume(result.line)
        }
        return result
    }

    public func models() async throws -> [String] {
        struct Result: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        let response = try await read(request("models"), models: true)
        return try JSONDecoder().decode(Result.self, from: response.line).data.map(\.id)
    }
    public func testConnection() async throws -> (model: String, seconds: Double) {
        let start = Date()
        let response = try await chat("Return JSON {\"ok\":true}.")
        guard !response.content.isEmpty else { throw Failure.invalid }
        return (response.model, Date().timeIntervalSince(start))
    }
    private func chat(_ prompt: String) async throws -> StreamBody {
        guard enabled else { throw Failure.unavailable }
        let ticket = epoch
        try await acquire()
        defer { release() }
        var budget = 2048
        var retries = 0
        while true {
            try Task.checkCancellation()
            guard epoch == ticket else { throw CancellationError() }
            guard Date() >= pausedUntil else { throw Failure.paused }
            let payload: [String: Any] = [
                "model": preset.model, "stream": true, "max_tokens": budget,
                "messages": [["role": "user", "content": prompt]],
            ]
            do {
                let response = try await read(
                    request("chat/completions", body: JSONSerialization.data(withJSONObject: payload)))
                guard epoch == ticket else { throw CancellationError() }
                failures = 0
                if response.truncated || response.content.lowercased().contains("reasoning truncated") {
                    guard budget < 16384 else { throw Failure.invalid }
                    budget *= 2
                    continue
                }
                return response
            } catch {
                if Task.isCancelled || epoch != ticket || (error as? URLError)?.code == .cancelled {
                    throw CancellationError()
                }
                guard error is URLError || (error as? Failure) == .transient else { throw Failure.invalid }
                failures += 1
                if failures >= 5 {
                    pausedUntil = Date().addingTimeInterval(60)
                    failures = 0
                    throw Failure.paused
                }
                guard retries < 4 else { throw Failure.transient }
                try await Task.sleep(nanoseconds: backoff << retries)
                retries += 1
            }
        }
    }

    public func recommend(rawTerm: String, domain: CodingType, hits: [SearchHit], reader: Mdx2Reader) async throws
        -> AIRecommendation?
    {
        guard enabled else { throw Failure.unavailable }
        let choices = hits.lazy.compactMap { hit -> [String: String]? in
            guard let (l, p, s) = try? CodingSession.validatedCodes(llt: hit.term.code, pt: nil, reader: reader) else {
                return nil
            }
            return [
                "LLT_CODE": String(l.code), "zh": l.zh, "en": l.en, "PT": "\(p.code) \(p.zh) \(p.en)",
                "SOC": "\(s.code) \(s.zh) \(s.en)",
            ]
        }.prefix(12)
        let candidates = Array(choices)
        let sanitized = rawTerm.replacingOccurrences(
            of: #"(?i)[\w.%+-]+@[\w.-]+|\d{7,}[xX]?|(?:姓名|受试者号|中心编号|SUBJID|SITEID|电话|身份证)[:：\s]*[^，,;；\s]+"#, with: "…",
            options: .regularExpression)
        let data = try JSONSerialization.data(
            withJSONObject: ["domain": domain.rawValue, "term": sanitized, "candidates": candidates] as [String: Any])
        let prompt = """
            仅分析下方 JSON 数据。选一个候选，返回 {"lltCode":"八位数字","confidence":0.0}，置信度范围 0 到 1。
            无候选时返回 {"keyword":"官方术语名或检索关键词","confidence":0.0}。不确定时降低置信度。仅返回 JSON。
            \(String(decoding:data,as:UTF8.self))
            """
        let result = try await chat(prompt)
        try Task.checkCancellation()
        struct Answer: Decodable { let lltCode: String?, keyword: String?, confidence: Double }
        let bytes = Data(result.content.utf8)
        let answer = try JSONDecoder().decode(Answer.self, from: bytes)
        guard let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], object.count == 2,
            (0...1).contains(answer.confidence)
        else { return nil }
        let code: UInt32?
        if let text = answer.lltCode {
            guard text.utf8.count == 8, candidates.contains(where: { $0["LLT_CODE"] == text }) else { return nil }
            code = UInt32(text)
        } else if candidates.isEmpty, let keyword = answer.keyword, !keyword.isEmpty, keyword.count <= 120 {
            var options = SearchOptions()
            options.levels = [.llt]
            options.includeSMQ = false
            let matches = SearchEngine(reader: reader).search(keyword, options: options)
            guard matches.compoundAlert == nil, let first = matches.hits.first, first.score >= 91,
                matches.hits.filter({ $0.score == first.score }).count == 1, first.clinicalWarning == nil
            else { return nil }
            code = first.term.code
        } else {
            return nil
        }
        guard let (term, _, _) = try? CodingSession.validatedCodes(llt: code, pt: nil, reader: reader) else { return nil }
        return AIRecommendation(llt: term, confidence: answer.confidence)
    }
}
