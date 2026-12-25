import XCTest

@testable import MedDRAApp
@testable import MedDRACore

private final class StubHTTP: URLProtocol {
  enum Reply {
    case body(Int, String, String)
    case hold
    case pending(String)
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
    if case .pending(let chunk) = reply {
      let response = HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "text/event-stream"])!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      if !chunk.isEmpty { client?.urlProtocol(self, didLoad: Data(chunk.utf8)) }
      return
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
      enabled: enabled, preset: .dgx, apiKey: key, protocolClasses: [StubHTTP.self],
      backoffNanoseconds: 1)
  }
  private func chunk(_ value: String, finish: String = "stop", sse: Bool = false) -> String {
    let data = try! JSONSerialization.data(withJSONObject: [
      "model": "mock",
      "choices": [
        [
          sse ? "delta" : "message": ["content": value, "reasoning": "unused"],
          "finish_reason": finish,
        ]
      ],
    ])
    return String(decoding: data, as: UTF8.self)
  }
  private func ordinary(_ answer: String) -> StubHTTP.Reply {
    .body(200, "application/json", chunk(answer))
  }
  private func stream(_ answer: String) -> StubHTTP.Reply {
    let mid = answer.index(answer.startIndex, offsetBy: answer.count / 2)
    let first = chunk(String(answer[..<mid]), sse: true)
    let last = chunk(String(answer[mid...]), sse: true)
    return .body(
      200, "text/event-stream",
      ": keepalive\r\n\r\ndata: \(first)\r\n\r\ndata: \(last)\n\ndata: [DONE]\n\n")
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
    let request = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: StubHTTP.bodies[0]) as? [String: Any])
    XCTAssertEqual(request["stream"] as? Bool, true)
    let text = try XCTUnwrap((request["messages"] as? [[String: String]])?.last?["content"])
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
      #"{"lltCode":"10051608","confidence":0.5}"#, "invalid",
      #"{"lltCode":"10051608","confidence":0.98}"#,
    ] {
      StubHTTP.reset([ordinary(answer)])
      try await session.suggestBatch(client: client())
      XCTAssertEqual(StubHTTP.bodies.count, 1)
      XCTAssertFalse(String(decoding: StubHTTP.bodies[0], as: UTF8.self).contains("SECRET"))
      let rows = await session.summaries(scope: .all)
      XCTAssertEqual(rows[1].status, answer.contains("0.98") ? .matched : .attention)
      let coded = try await session.exportCodedCSV()
      XCTAssertEqual(
        String(decoding: coded, as: UTF8.self).contains("10051608"), answer.contains("0.98"))
    }
  }

  func testBackoffTruncationAndKeywordLookup() async throws {
    let reader = try V22Tests().licensed()
    let ai = client()
    StubHTTP.reset([
      .body(429, "application/json", ""), .body(503, "application/json", ""),
      .body(200, "application/json", chunk("", finish: "length")),
      stream(#"{"keyword":"头痛","confidence":0.99}"#),
      ordinary(#"{"lltCode":"10019211","confidence":0.99}"#),
    ])
    let result = try await ai.recommend(rawTerm: "口语", domain: .ae, hits: [], reader: reader)
    XCTAssertEqual(result?.llt.code, 10_019_211)
    let budgets = try StubHTTP.bodies.map {
      (try JSONSerialization.jsonObject(with: $0) as? [String: Any])?["max_tokens"] as? Int
    }
    XCTAssertEqual(budgets, [2048, 2048, 2048, 4096, 2048])
    StubHTTP.reset(Array(repeating: .body(429, "application/json", ""), count: 6))
    for _ in 0..<2 {
      do {
        _ = try await ai.recommend(rawTerm: "口语", domain: .ae, hits: [], reader: reader)
        XCTFail()
      } catch LLMClient.Failure.paused {} catch LLMClient.Failure.http(429) {}
    }
    XCTAssertEqual(StubHTTP.bodies.count, 5)
  }

  func testCancellationReleasesPermitAndModels() async throws {
    let ai = client()
    StubHTTP.reset([.hold] + catalog + [ordinary("{}")] + catalog)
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
    XCTAssertEqual(status.model, "qwen")
    let list = try await ai.models()
    XCTAssertEqual(list, DGXModel.all.map(\.id))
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
    StubHTTP.reset([
      stream(#"{"keyword":"恶心","confidence":0.99}"#),
      ordinary(#"{"lltCode":"10000100","confidence":0.99}"#),
    ])
    let doc = try ListingParser.parse(
      data: Data("AETERM,SITEID\n呕吐,PRIVATE\nxyzxyzxyz,PRIVATE".utf8), filename: "synthetic.csv")
    app.coding.document = doc
    await app.applyColumnMapping(
      overrides: doc.suggestedColumns, metaColumns: doc.suggestedMetaColumns)
    XCTAssertEqual(StubHTTP.bodies.count, 2)
    XCTAssertEqual(app.coding.lastDelta?.index, 1)
    XCTAssertEqual(app.coding.lastDelta?.row.source, "AI 匹配")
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
    do {
      _ = try await offline.models()
      XCTFail()
    } catch LLMClient.Failure.unavailable {}
    do {
      _ = try await offline.testConnection()
      XCTFail()
    } catch LLMClient.Failure.unavailable {}
    do {
      _ = try await offline.recommend(rawTerm: "咳嗽", domain: .ae, hits: [], reader: reader)
      XCTFail()
    } catch LLMClient.Failure.unavailable {}
    XCTAssertTrue(StubHTTP.bodies.isEmpty)
  }

  @MainActor func testKeysIsolatedByEndpoint() throws {
    let root = CodingEngineTests().root()
    defer { try? FileManager.default.removeItem(at: root) }
    let resolver = CredentialResolver(file: root, environment: "synthetic", lookup: { _ in nil })
    let app = AppState(
      prefsStore: .init(ephemeral: true), cache: root, credentialResolver: resolver)
    XCTAssertTrue(app.aiEnabled && app.aiClient.enabled)
    XCTAssertEqual(app.currentAIPreset, .dgx)
    XCTAssertNil(app.aiEnabledExplicit)
    app.endpointID = .publicCN
    XCTAssertFalse(app.aiClient.enabled)
    app.aiApiKey = "synthetic"
    app.endpointID = .custom
    app.aiCustomURL = "https://a.invalid"
    app.aiApiKey = "synthetic"
    app.aiCustomURL = "https://b.invalid"
    XCTAssertFalse(app.aiClient.enabled)
    app.endpointID = .dgx
    app.aiEnabled = false
    XCTAssertFalse(app.aiClient.enabled)
    XCTAssertEqual(app.aiEnabledExplicit, false)
    var prefs = try JSONDecoder().decode(StoredPreferences.self, from: Data("{}".utf8))
    XCTAssertEqual(prefs.modelID, "qwen")
    prefs.aiEnabledExplicit = false
    prefs.effortByModel = ["qwen": "xhigh"]
    let data = try JSONEncoder().encode(prefs)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("synthetic"))
    XCTAssertEqual(
      try JSONDecoder().decode(StoredPreferences.self, from: data).aiEnabledExplicit, false)
  }

  private var catalog: [StubHTTP.Reply] {
    [
      .body(
        200, "application/json",
        #"{"data":[{"id":"glm","status":"unloaded"},{"id":"qwen-image"},{"id":"qwen","status":{"value":"unloaded"}},{"id":"deepseek"},{"id":"lingsante","status":"loaded"},{"id":"glm:fast"},{"id":"inkling"},{"id":"deepseek-x"}]}"#
      ),
      .body(200, "application/json", #"{"models":{"glm:fast":{"status":"loaded"}}}"#),
    ]
  }
  func testCatalogAndEviction() async throws {
    for model in DGXModel.all {
      var preset = LLMPreset.dgx
      preset.model = model.id
      let ai = LLMClient(
        enabled: true, preset: preset, apiKey: "test", protocolClasses: [StubHTTP.self])
      StubHTTP.reset(catalog + catalog + [stream("OK")])
      let c = try await ai.probeCatalog()
      XCTAssertEqual(c.models, DGXModel.all.map(\.id))
      XCTAssertEqual(c.status["qwen"], .resident)
      let first = try await ai.probeFirstToken()
      if !model.isAlwaysResident && model.id != "glm:fast" {
        XCTAssertEqual(first, .requiresConfirmation)
        XCTAssertEqual(StubHTTP.bodies.count, 4)
        StubHTTP.reset(catalog + [stream("OK")])
        _ = try await ai.probeFirstToken(confirmedEviction: true)
      }
      let req = try XCTUnwrap(
        try JSONSerialization.jsonObject(with: StubHTTP.bodies.last!) as? [String: Any])
      XCTAssertEqual(req["model"] as? String, model.id)
      XCTAssertEqual(req["max_tokens"] as? Int, 32)
      XCTAssertEqual(req["stream"] as? Bool, true)
      XCTAssertEqual((req["messages"] as? [[String: String]])?.first?["role"], "system")
      XCTAssertNil(req["store"])
      XCTAssertNil(req["chat_template_kwargs"])
      XCTAssertNil(req["repetition_penalty"])
      if model.id == "qwen" {
        XCTAssertEqual(req["temperature"] as? Double, 0.6)
        XCTAssertEqual(req["top_p"] as? Double, 0.95)
        XCTAssertEqual(req["top_k"] as? Int, 20)
        XCTAssertEqual(req["reasoning_effort"] as? String, "low")
      } else if model.id == "deepseek" {
        XCTAssertEqual(req["reasoning_effort"] as? String, "none")
      } else if model.id == "glm:fast" {
        XCTAssertNil(req["reasoning_effort"])
      }
    }
  }
}

extension LLMClientTests {
  func testStageTimeoutsAndHTTP() async throws {
    let reader = try V22Tests().licensed()
    for (phase, reply) in [
      (LLMClient.Failure.connectionTimeout, StubHTTP.Reply.hold), (.firstTimeout, .pending("")),
      (.idleTimeout, .pending("data: \(chunk("x",finish:"",sse:true))\n\n")),
      (.totalTimeout, .hold),
    ] {
      var limits = AITimeouts()
      switch phase {
      case .connectionTimeout: limits.connection = 0.15
      case .firstTimeout: limits.firstToken = 0.15
      case .idleTimeout: limits.idle = 0.15
      default: limits.total = 0.15
      }
      let ai = LLMClient(
        enabled: true, apiKey: "test", protocolClasses: [StubHTTP.self], timeouts: limits)
      StubHTTP.reset([reply])
      do {
        _ = try await ai.recommend(rawTerm: "头痛", domain: .ae, hits: [], reader: reader)
        XCTFail()
      } catch { XCTAssertEqual(error as? LLMClient.Failure, phase) }
    }
    for n in [400, 401, 403, 404, 429, 502, 503, 504] {
      StubHTTP.reset([.body(n, "application/json", "sensitive text")])
      do {
        _ = try await client().probeCatalog()
        XCTFail()
      } catch {
        XCTAssertEqual(error as? LLMClient.Failure, .http(n))
        XCTAssertTrue(error.localizedDescription.contains(String(n)))
        XCTAssertFalse(error.localizedDescription.contains("sensitive"))
      }
    }
  }

  func testReasoningFenceAndRowActions() async throws {
    let reader = try V22Tests().licensed()
    let run = try QuickCoding("血小板升高", reader: reader)
    let local = try await run.run()
    let id = local[0].id
    let fence = String(repeating: "\u{60}", count: 3)
    let answer = #"{ "lltCode":"10051608","confidence":0.89,"rationale":"检查结果升高" }"#
    let chunks = [
      #"{ "choices":[{"delta":{"reasoning_content":"reasoning only"}}]}"#,
      chunk("<thi", finish: "", sse: true), chunk("nk>private</thin", finish: "", sse: true),
      chunk("k>\n\(fence)json\n\(answer)\n\(fence)", sse: true),
    ]
    StubHTTP.reset([
      .body(
        200, "text/event-stream",
        chunks.map { "data: " + $0 + "\n\n" }.joined() + "data: [DONE]\n\n")
    ])
    let delta = try await run.session.requestAI(id: id, client: client())
    XCTAssertEqual(delta?.row.sourceKind, .aiSuggestion)
    let detail = try await run.session.detail(id: id)
    XCTAssertEqual(detail.ai?.rationale, "检查结果升高")
    XCTAssertEqual(detail.ai?.modelName, "qwen")
    let body = try XCTUnwrap(
      try JSONSerialization.jsonObject(with: StubHTTP.bodies[0]) as? [String: Any])
    XCTAssertEqual(body["reasoning_effort"] as? String, "high")
    do {
      try await run.session.acceptDisplayed(id: id, expectedLLT: 10_019_211)
      XCTFail()
    } catch {}
    let accepted = try await run.session.acceptDisplayed(id: id, expectedLLT: 10_051_608)
    XCTAssertEqual(accepted.decision.state, .accepted)
    let high = try QuickCoding("血小板升高", reader: reader)
    _ = try await high.run()
    StubHTTP.reset([ordinary(answer.replacingOccurrences(of: "0.89", with: "0.90"))])
    let result = try await high.session.supplementAI(client())
    XCTAssertEqual(result.matched, 1)
    let csv = try await high.session.exportCodedCSV()
    XCTAssertTrue(String(decoding: csv, as: UTF8.self).contains("AI 匹配"))
    StubHTTP.reset([.body(401, "text/plain", "private")])
    let failed = try await runFailureBatch(reader)
    XCTAssertEqual(failed.failed, 1)
    XCTAssertEqual(failed.skipped, 1)
    XCTAssertTrue(failed.firstError?.contains("401") == true)
  }

  private func runFailureBatch(_ reader: Mdx2Reader) async throws -> AIBatchResult {
    let run = try QuickCoding("多处关节疼痛\n血小板升高", reader: reader)
    _ = try await run.run()
    return try await run.session.supplementAI(client())
  }

  @MainActor func testAuditAIPreviewOnly() async throws {
    let reader = try V22Tests().licensed()
    let app = AppState(prefsStore: .init(ephemeral: true))
    app.activeReader = reader
    app.aiClient = client()
    let doc = try ListingParser.parse(
      data: Data("AETERM,AELLTCD\n血小板升高,10019211".utf8), filename: "test.csv")
    try await app.startAudit(document: doc)
    let audit = try XCTUnwrap(app.audit)
    StubHTTP.reset([ordinary(#"{"lltCode":"10051608","confidence":0.99,"rationale":"检查结果"}"#)])
    let suggestion = try await app.requestAuditAI(rowID: audit.rows[0].id)
    XCTAssertEqual(suggestion?.llt.code, 10_051_608)
    XCTAssertFalse(app.auditHasUnsavedEdits)
    let actions = await audit.resolutions
    XCTAssertTrue(actions.isEmpty)
  }
}

extension LLMClientTests {
  func testSharedQueueAndCancellation() async throws {
    let first = client(), second = client()
    StubHTTP.reset([.hold] + catalog)
    let held = Task { try await first.probeCatalog() }
    for _ in 0..<100 where StubHTTP.bodies.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
    let queued = Task { try await second.probeCatalog() }
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(StubHTTP.bodies.count, 1)
    held.cancel()
    do { _ = try await held.value; XCTFail() } catch is CancellationError {}
    let result = try await queued.value
    XCTAssertEqual(result.models.count, 7)
    XCTAssertEqual(StubHTTP.bodies.count, 3)
  }

  func testRiskCannotAutoExportAfterKeywordRecall() async throws {
    let reader = try V22Tests().licensed()
    let run = try QuickCoding("血小板降低\n高钾\n恶心呕吐", reader: reader)
    let rows = try await run.run()
    for row in rows.prefix(2) {
      StubHTTP.reset([
        ordinary(#"{"keyword":"血小板计数升高","confidence":1}"#),
        ordinary(#"{"lltCode":"10051608","confidence":1,"rationale":"相反或不同系统"}"#),
      ])
      let result = try await run.session.requestAI(id: row.id, client: client())
      XCTAssertEqual(result?.row.status, .attention)
    }
    StubHTTP.reset([])
    let skipped = try await run.session.requestAI(id: rows[2].id, client: client())
    XCTAssertNil(skipped)
    XCTAssertTrue(StubHTTP.bodies.isEmpty)
    let csv = try await run.session.exportCodedCSV()
    XCTAssertFalse(String(decoding: csv, as: UTF8.self).contains("10051608"))
  }
}

extension LLMClientTests {
  @MainActor func testClosingFileCancelsBatchBeforeNextRow() async throws {
    let reader = try V22Tests().licensed()
    let app = AppState(prefsStore: .init(ephemeral: true))
    app.activeReader = reader
    app.aiClient = client()
    let q = try QuickCoding("多处关节疼痛\n血小板升高", reader: reader)
    _ = try await q.run()
    try app.installCoding(q.session, count: 2)
    await app.coding.refreshFromSession(reader: reader)
    StubHTTP.reset([.hold])
    let work = Task { try await app.runAIBatchForAttention() }
    for _ in 0..<100 where StubHTTP.bodies.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
    app.closeCurrentCodingSession()
    do { _ = try await work.value; XCTFail() } catch is CancellationError {}
    XCTAssertEqual(StubHTTP.bodies.count, 1)
    XCTAssertNil(app.coding.session)
    XCTAssertNil(app.lastAIBatch)
  }
}
