import XCTest

@testable import MedDRAApp
@testable import MedDRACore

private final class StubHTTP: URLProtocol {
    enum Reply {
        case body(Int, String, String)
        case hold
    }
    static let lock = NSLock()
    static var queue = [Reply](), requests = [Data](), stopped = 0
    static func reset(_ replies: [Reply]) {
        lock.withLock {
            requests = []
            queue = replies
            stopped = 0
        }
    }
    static var bodies: [Data] { lock.withLock { requests } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let n = stream.read(&buffer, maxLength: 1024)
                if n <= 0 { break }
                body.append(contentsOf: buffer.prefix(n))
            }
        }
        let reply = Self.lock.withLock { () -> Reply in
            Self.requests.append(body)
            return Self.queue.isEmpty ? .body(400, "application/json", "") : Self.queue.removeFirst()
        }
        guard case .body(let status, let mime, let text) = reply else { return }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": mime])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for b in text.utf8 { client?.urlProtocol(self, didLoad: Data([b])) }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { Self.lock.withLock { Self.stopped += 1 } }
}

final class LLMClientTests: XCTestCase {
    private func client(_ enabled: Bool = true, key: String = "test-only") -> LLMClient {
        LLMClient(
            enabled: enabled, preset: .studio, apiKey: key, concurrency: 1, protocolClasses: [StubHTTP.self],
            backoffNanoseconds: 1)
    }
    private func chunk(_ value: String, finish: String = "stop", sse: Bool = false) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [
            "model": "mock",
            "choices": [[sse ? "delta" : "message": ["content": value, "reasoning": "unused"], "finish_reason": finish]],
        ])
        return String(decoding: data, as: UTF8.self)
    }
    private func ordinary(_ answer: String) -> StubHTTP.Reply { .body(200, "application/json", chunk(answer)) }
    private func stream(_ answer: String) -> StubHTTP.Reply {
        let mid = answer.index(answer.startIndex, offsetBy: answer.count / 2)
        let first = chunk(String(answer[..<mid]), sse: true)
        let last = chunk(String(answer[mid...]), sse: true)
        return .body(200, "text/event-stream", ": keepalive\r\n\r\ndata: \(first)\r\n\r\ndata: \(last)\n\ndata: [DONE]\n\n")
    }

    func testOfflineAndStreamWithTopTwelve() async throws {
        let reader = try V22Tests().licensed()
        var o = SearchOptions()
        o.levels = [.llt]
        let hits = SearchEngine(reader: reader).search("头痛", options: o).hits
        XCTAssertGreaterThan(hits.count, 12)
        StubHTTP.reset([stream(#"{"lltCode":"10019211","confidence":0.97}"#)])
        for offline in [client(false), client(key: " ")] {
            do {
                _ = try await offline.recommend(rawTerm: "头痛", domain: .ae, hits: hits, reader: reader)
                XCTFail("Disabled recommendations must throw")
            } catch LLMClient.Failure.unavailable {}
        }
        XCTAssertTrue(StubHTTP.bodies.isEmpty)
        let answer = try await client().recommend(
            rawTerm: "头痛，姓名:测试，SUBJID:TEST001", domain: .ae, hits: hits, reader: reader)
        XCTAssertEqual(answer?.llt.code, 10_019_211)
        let request = try XCTUnwrap(try JSONSerialization.jsonObject(with: StubHTTP.bodies[0]) as? [String: Any])
        XCTAssertEqual(request["stream"] as? Bool, true)
        let text = try XCTUnwrap((request["messages"] as? [[String: String]])?.first?["content"])
        XCTAssertFalse(text.contains("TEST001"))
        XCTAssertFalse(text.contains("测试"))
        let data = Data(text.split(separator: "\n").last!.utf8)
        let payload = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let choices = try XCTUnwrap(payload["candidates"] as? [[String: String]])
        XCTAssertEqual(choices.count, 12)
        XCTAssertEqual(choices.map { $0["LLT_CODE"]! }, hits.prefix(12).map { String($0.term.code) })
        XCTAssertTrue(choices.allSatisfy { Set($0.keys) == ["zh", "en", "LLT_CODE", "SOC", "PT"] })
    }

    func testAutomaticRoutingBlocksFabricationAndLowConfidence() async throws {
        let reader = try V22Tests().licensed()
        let listing = try CodingEngineTests().listing(
            "AETERM,SUBJID,姓名,SITEID\n头痛,SECRET1,SECRET2,SECRET3\n血小板升高,SECRET1,SECRET2,SECRET3")
        let session = try CodingSession(listing: listing, reader: reader)
        for answer in [
            #"{"lltCode":"99999999","confidence":1}"#, #"{"lltCode":"10042447","confidence":1}"#,
            #"{"lltCode":"10051608","confidence":0.5}"#, "invalid", #"{"lltCode":"10051608","confidence":0.98}"#,
        ] {
            StubHTTP.reset([ordinary(answer)])
            try await session.suggestBatch(client: client())
            XCTAssertEqual(StubHTTP.bodies.count, 1)
            XCTAssertFalse(String(decoding: StubHTTP.bodies[0], as: UTF8.self).contains("SECRET"))
            let rows = await session.summaries(scope: .all)
            XCTAssertEqual(rows[1].status, answer.contains("0.98") ? .matched : .attention)
            let coded = try await session.exportCodedCSV()
            XCTAssertEqual(String(decoding: coded, as: UTF8.self).contains("10051608"), answer.contains("0.98"))
        }
    }

    func testBackoffTruncationAndKeywordLookup() async throws {
        let reader = try V22Tests().licensed()
        let ai = client()
        StubHTTP.reset([
            .body(429, "application/json", ""), .body(503, "application/json", ""),
            .body(200, "application/json", chunk("", finish: "length")), stream(#"{"keyword":"头痛","confidence":0.99}"#),
        ])
        let result = try await ai.recommend(rawTerm: "口语", domain: .ae, hits: [], reader: reader)
        XCTAssertEqual(result?.llt.code, 10_019_211)
        let budgets = try StubHTTP.bodies.map {
            (try JSONSerialization.jsonObject(with: $0) as? [String: Any])?["max_tokens"] as? Int
        }
        XCTAssertEqual(budgets, [2048, 2048, 2048, 4096])
        StubHTTP.reset(Array(repeating: .body(429, "application/json", ""), count: 6))
        for _ in 0..<2 {
            do {
                _ = try await ai.testConnection()
                XCTFail()
            } catch LLMClient.Failure.paused {}
        }
        XCTAssertEqual(StubHTTP.bodies.count, 5)
    }

    func testCancellationReleasesPermitAndModels() async throws {
        let ai = client()
        StubHTTP.reset([.hold, ordinary("{}"), .body(200, "application/json", #"{"data":[{"id":"mock"}]}"#)])
        let task = Task { try await ai.testConnection() }
        for _ in 0..<100 where StubHTTP.bodies.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(StubHTTP.bodies.count, 1)
        await ai.cancelAll()
        do {
            _ = try await task.value
            XCTFail()
        } catch is CancellationError {}
        // URLSession completes its continuation and dispatches stopLoading independently.
        for _ in 0..<100 {
            if StubHTTP.lock.withLock({ StubHTTP.stopped > 0 }) { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertGreaterThan(StubHTTP.lock.withLock { StubHTTP.stopped }, 0)
        let status = try await ai.testConnection()
        XCTAssertEqual(status.model, "mock")
        let list = try await ai.models()
        XCTAssertEqual(list, ["mock"])
    }
}

extension LLMClientTests {
    func testSwitchVersionInterruptsInFlightSuggestion() async throws {
        let h = CodingEngineTests()
        let root = h.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let reader = try h.fixture(root)
        let next = try h.fixture(root, version: "29.0")
        let ai = client()
        let session = try CodingSession(listing: h.listing("AETERM\n未知"), reader: reader)
        StubHTTP.reset([.hold])
        let work = Task { try await session.suggestBatch(client: ai) }
        for _ in 0..<100 where StubHTTP.bodies.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertEqual(StubHTTP.bodies.count, 1)
        await session.updateActiveDictionary(next)
        do {
            try await work.value
            XCTFail()
        } catch is CancellationError {}
        // URLSession completes its continuation and dispatches stopLoading independently.
        for _ in 0..<100 {
            if StubHTTP.lock.withLock({ StubHTTP.stopped > 0 }) { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertGreaterThan(StubHTTP.lock.withLock { StubHTTP.stopped }, 0)
        let rows = await session.summaries(scope: .all)
        XCTAssertEqual(rows.first?.status, .attention)
    }
}

extension LLMClientTests {
    @MainActor func testAppStateAIUsesSingleRowDelta() async throws {
        let helper = CodingEngineTests()
        let dir = helper.root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try helper.fixture(dir)
        let app = AppState(prefsStore: PreferencesStore(ephemeral: true), cache: dir)
        app.activeReader = reader
        app.aiClient = client()
        StubHTTP.reset([stream(#"{"keyword":"恶心","confidence":0.99}"#)])
        let doc = try ListingParser.parse(
            data: Data("AETERM,SITEID\n呕吐,PRIVATE\nxyzxyzxyz,PRIVATE".utf8), filename: "synthetic.csv")
        app.coding.document = doc
        await app.applyColumnMapping(overrides: doc.suggestedColumns, metaColumns: doc.suggestedMetaColumns)
        XCTAssertEqual(StubHTTP.bodies.count, 1)
        XCTAssertEqual(app.coding.lastDelta?.index, 1)
        XCTAssertEqual(app.coding.lastDelta?.row.source, "AI 建议")
        XCTAssertEqual(app.coding.rowSummaries.map(\.status), [.matched, .matched])
        XCTAssertEqual(app.coding.rowSummaries.map { $0.llt?.code }, [10_000_101, 10_000_100])
        XCTAssertFalse(app.coding.hasUnsavedHumanEdits)
        XCTAssertFalse(app.coding.supplementingAI)
        XCTAssertFalse(app.coding.isSuggesting)
    }
}

extension LLMClientTests {
    func testDisabledClientRefusesAllRequestsWithConfiguredKey() async throws {
        StubHTTP.reset([])
        let reader = try V22Tests().licensed()
        let offline = client(false)
        do { _ = try await offline.models(); XCTFail() } catch LLMClient.Failure.unavailable {}
        do { _ = try await offline.testConnection(); XCTFail() } catch LLMClient.Failure.unavailable {}
        do {
            _ = try await offline.recommend(rawTerm: "咳嗽", domain: .ae, hits: [], reader: reader)
            XCTFail()
        } catch LLMClient.Failure.unavailable {}
        XCTAssertTrue(StubHTTP.bodies.isEmpty)
    }

    @MainActor func testInMemoryKeysFollowPresetAndCustomAddress() {
        let root = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(prefsStore: PreferencesStore(ephemeral: true), cache: root)
        app.aiEnabled = true
        app.aiApiKey = "fake-cms"
        app.aiPresetIndex = 1
        XCTAssertFalse(app.aiClient.enabled)
        XCTAssertEqual(app.aiApiKey, "")
        app.aiApiKey = "fake-dgx"
        app.aiPresetIndex = 2
        XCTAssertTrue(app.aiApiKey.isEmpty)
        app.aiApiKey = "fake-studio"
        app.aiPresetIndex = 3
        app.aiCustomURL = "https://a.invalid"
        app.aiApiKey = "fake-a"
        app.aiCustomURL = "https://b.invalid"
        XCTAssertFalse(app.aiClient.enabled)
        app.aiCustomURL = "https://a.invalid"
        XCTAssertEqual(app.aiApiKey, "fake-a")
        app.loadCMSKeyFromLocalEnvironment { " fake-local " }
        XCTAssertEqual(app.aiPresetID, "cms")
        XCTAssertEqual(app.aiApiKey, "fake-local")
        XCTAssertEqual(app.aiClient.preset, .cms)
        XCTAssertEqual(app.aiKey(for: "studio"), "fake-studio")
        app.aiPresetIndex = 1
        XCTAssertEqual(app.aiApiKey, "fake-dgx")
        app.aiEnabled = false
        XCTAssertFalse(app.aiClient.enabled)
        app.aiApiKey = ""
        XCTAssertEqual(app.aiKey(for: "cms"), "fake-local")
    }
}
