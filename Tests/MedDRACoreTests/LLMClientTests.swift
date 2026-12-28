import XCTest

@testable import MedDRAApp
@testable import MedDRACore

private final class StubHTTP: URLProtocol {
  enum Reply {
    case body(Int, String, String)
    case hold
    case network(Int)
    case roundTrip
    case pending(String)
  }
  static let lock = NSLock()
  static var paths = [String]()
  static var queue = [Reply](), requests = [Data](), stopped = 0
  static func reset(_ replies: [Reply]) {
    lock.withLock {
      requests = []
      paths = []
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
      Self.paths.append(request.url?.path ?? "")
      Self.requests.append(body)
      return Self.queue.isEmpty ? .body(400, "application/json", "") : Self.queue.removeFirst()
    }
    if case .roundTrip = reply {
      let request = try! JSONSerialization.jsonObject(with:body) as! [String:Any]
      let messages = request["messages"] as! [[String:String]]
      let payload = try! JSONSerialization.jsonObject(with:Data(messages[1]["content"]!.utf8)) as! [String:Any]
      let items = payload["items"] as! [[String:Any]]
      let ids = items.map { $0["id"] as! String }
      let round = items[0]["round"] as! Int
      let delay = ids.contains("13") && round == 1 ? 1.0 : 0.015
      var answers = [String:Any]()
      for id in ids {
        if round == 1 { answers[id] = "头痛" }
        else { answers[id] = ["10019211",0.99] as [Any] }
      }
      let value = String(decoding:try! JSONSerialization.data(withJSONObject:answers),as:UTF8.self)
      let data = try! JSONSerialization.data(withJSONObject:["choices":[["message":["content":value],"finish_reason":"stop"]]])
      DispatchQueue.global().asyncAfter(deadline:.now()+delay) { [self] in
        let response = HTTPURLResponse(url:self.request.url!,statusCode:200,httpVersion:nil,
                                       headerFields:["Content-Type":"application/json"])!
        client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:data)
        client?.urlProtocolDidFinishLoading(self)
      }
      return
    }
    if case .network(let code) = reply {
      client?.urlProtocol(self, didFailWithError: NSError(domain: NSURLErrorDomain, code: code))
      return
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
    if text.utf8.count > 16_384 {
      client?.urlProtocol(self, didLoad: Data(text.utf8))
    } else {
      for b in text.utf8 { client?.urlProtocol(self, didLoad: Data([b])) }
    }
    client?.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() { Self.lock.withLock { Self.stopped += 1 } }
}

final class LLMClientTests: XCTestCase {
  private var qwen: LLMPreset {
    #if INTERNAL_DGX
    var preset = LLMPreset.dgx
    preset.model = "qwen"
    return preset
    #else
    LLMPreset(name: "Test", baseURL: URL(string: "https://gateway.invalid/v1")!, model: "qwen")
    #endif
  }
  private func client(_ enabled: Bool = true, key: String = "test-only") -> LLMClient {
    LLMClient(
      enabled: enabled, preset: qwen, apiKey: key, protocolClasses: [StubHTTP.self],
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
    StubHTTP.reset(catalog + [stream(#"{"lltCode":"10019211","confidence":0.97}"#)])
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
      try JSONSerialization.jsonObject(with: StubHTTP.bodies[1]) as? [String: Any])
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
      StubHTTP.reset(catalog + [ordinary(packet(answer)),ordinary(packet(answer))])
      try await session.suggestBatch(client: client())
      XCTAssertEqual(StubHTTP.bodies.count, answer.contains("10051608") ? 2 : 3)
      XCTAssertFalse(String(decoding: StubHTTP.bodies[1], as: UTF8.self).contains("SECRET"))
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
    StubHTTP.reset(catalog + [
      .body(429, "application/json", ""), .body(503, "application/json", ""),
      .body(200, "application/json", chunk("", finish: "length")),
      stream(#"{"keyword":"头痛","confidence":0.99}"#),
      ordinary(#"{"lltCode":"10019211","confidence":0.99}"#),
    ])
    let result = try await ai.recommend(rawTerm: "口语", domain: .ae, hits: [], reader: reader)
    XCTAssertEqual(result?.llt.code, 10_019_211)
    let budgets = try StubHTTP.bodies.dropFirst().map {
      (try JSONSerialization.jsonObject(with: $0) as? [String: Any])?["max_tokens"] as? Int
    }
    XCTAssertEqual(budgets, Array(repeating: 32_768, count: 5))
    StubHTTP.reset(catalog + Array(repeating: .body(429, "application/json", ""), count: 5) + catalog)
    for _ in 0..<2 {
      do {
        _ = try await ai.recommend(rawTerm: "口语", domain: .ae, hits: [], reader: reader)
        XCTFail()
      } catch LLMClient.Failure.paused {} catch LLMClient.Failure.http(429) {}
    }
    XCTAssertEqual(StubHTTP.bodies.filter { !$0.isEmpty }.count, 5)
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
    #if INTERNAL_DGX
    XCTAssertEqual(list, DGXModel.all.map(\.id))
    #else
    XCTAssertEqual(list, ["qwen"])
    #endif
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
    app.aiEnabled = true
    app.aiClient = client()
    StubHTTP.reset(catalog + [
      stream(packet(#"{"keyword":"恶心","confidence":0.99}"#)),
      ordinary(packet(#"{"lltCode":"10000100","confidence":0.99}"#)),
    ])
    let doc = try ListingParser.parse(
      data: Data("AETERM,SITEID\n呕吐,PRIVATE\nxyzxyzxyz,PRIVATE".utf8), filename: "synthetic.csv")
    app.coding.document = doc
    await app.applyColumnMapping(
      overrides: doc.suggestedColumns, metaColumns: doc.suggestedMetaColumns)
    XCTAssertEqual(StubHTTP.bodies.count, 3)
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
    let resolver = CredentialResolver(file: root, environment: ["CMS_SMK_API_KEY": "synthetic"], lookup: { _ in nil })
    let app = AppState(
      prefsStore: .init(ephemeral: true), cache: root, credentialResolver: resolver)
    XCTAssertTrue(app.aiEnabled && app.aiClient.enabled)
    XCTAssertEqual(app.currentAIPreset, .cms)
    XCTAssertNil(app.aiEnabledExplicit)
    #if INTERNAL_DGX
    app.endpointID = .dgx
    XCTAssertEqual(app.currentAIPreset, .dgx)
    XCTAssertFalse(app.aiClient.enabled)
    app.aiApiKey = "synthetic"
    #endif
    app.endpointID = .custom
    app.aiCustomURL = "https://a.invalid"
    app.aiApiKey = "synthetic"
    app.aiCustomURL = "https://b.invalid"
    XCTAssertFalse(app.aiClient.enabled)
    #if INTERNAL_DGX
    app.endpointID = .dgx
    #else
    app.endpointID = .cms
    #endif
    app.aiEnabled = false
    XCTAssertFalse(app.aiClient.enabled)
    XCTAssertEqual(app.aiEnabledExplicit, false)
    var prefs = try JSONDecoder().decode(StoredPreferences.self, from: Data("{}".utf8))
    XCTAssertEqual(prefs.modelID, LLMPreset.cmsModel)
    prefs.aiEnabledExplicit = false
    prefs.effortByModel = ["qwen": "xhigh"]
    let data = try JSONEncoder().encode(prefs)
    XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("synthetic"))
    XCTAssertEqual(
      try JSONDecoder().decode(StoredPreferences.self, from: data).aiEnabledExplicit, false)
  }

  private var catalog: [StubHTTP.Reply] {
    [.body(200,"application/json",#"""
    {"data":[
      {"id":"qwen","meta":{"llamaswap":{"type":"selector","targets":["DGX/q"]}},"status":{"value":"unloaded"}},
      {"id":"lingsante","meta":{"llamaswap":{"type":"selector","targets":["DGX/l"]}},"status":{"value":"unloaded"}},
      {"id":"deepseek","meta":{"llamaswap":{"type":"model"}},"status":{"value":"loaded"}},
      {"id":"glm","meta":{"llamaswap":{"type":"model"}},"status":{"value":"loaded"}},
      {"id":"glm:fast","meta":{"llamaswap":{"type":"alias","modelID":"glm"}}},
      {"id":"inkling","meta":{"llamaswap":{"type":"model"}},"status":{"value":"unloaded"}},
      {"id":"deepseek-x","meta":{"llamaswap":{"type":"model"}},"status":{"value":"unloaded"}},
      {"id":"qwen-image"}]}
    """#)]
  }
  private func packet(_ answer:String) -> String {
    #"{"items":[{"id":"1","# + answer.dropFirst() + "]}"
  }
  #if INTERNAL_DGX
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
      XCTAssertEqual(c.status["deepseek"],.resident)
      XCTAssertEqual(c.status["lingsante"],.onDemandWake)
      XCTAssertEqual(c.status["glm:fast"],.onDemandSwitch)
      if !model.isAlwaysResident {
        XCTAssertEqual(first, .requiresConfirmation)
        XCTAssertEqual(StubHTTP.bodies.count, 2)
        StubHTTP.reset(catalog + [stream("OK")])
        _ = try await ai.probeFirstToken(confirmedEviction: true)
      }
      let req = try XCTUnwrap(
        try JSONSerialization.jsonObject(with: StubHTTP.bodies.last!) as? [String: Any])
      XCTAssertEqual(req["model"] as? String, model.id)
      XCTAssertEqual(req["max_tokens"] as? Int, ["glm", "inkling"].contains(model.id) ? 65_536 : 32_768)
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
        XCTAssertEqual(req["reasoning_effort"] as? String, "low")
      } else if model.id == "glm:fast" {
        XCTAssertNil(req["reasoning_effort"])
      }
    }
  }
  #endif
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
        enabled: true, preset: qwen, apiKey: "test", protocolClasses: [StubHTTP.self], timeouts: limits)
      StubHTTP.reset(catalog + [reply])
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
        XCTAssertFalse(error.localizedDescription.contains(String(n)))
        XCTAssertEqual((error as? LLMClient.Failure)?.diagnostic,"HTTP \(n)")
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
    StubHTTP.reset(catalog + [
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
      try JSONSerialization.jsonObject(with: StubHTTP.bodies[1]) as? [String: Any])
    XCTAssertEqual(body["reasoning_effort"] as? String, "low")
    do {
      try await run.session.acceptDisplayed(id: id, expectedLLT: 10_019_211)
      XCTFail()
    } catch {}
    let accepted = try await run.session.acceptDisplayed(id: id, expectedLLT: 10_051_608)
    XCTAssertEqual(accepted.decision.state, .accepted)
    let high = try QuickCoding("血小板升高", reader: reader)
    _ = try await high.run()
    StubHTTP.reset(catalog + [ordinary(packet(answer.replacingOccurrences(of: "0.89", with: "0.90")))])
    let result = try await high.session.supplementAI(client())
    XCTAssertEqual(result.matched, 1)
    let csv = try await high.session.exportCodedCSV()
    XCTAssertTrue(String(decoding: csv, as: UTF8.self).contains("AI 匹配"))
    StubHTTP.reset(catalog + [.body(401, "text/plain", "private")])
    let failed = try await runFailureBatch(reader)
    XCTAssertEqual(failed.failed, 2)
    XCTAssertEqual(failed.skipped, 0)
    XCTAssertFalse(failed.firstError?.contains("401") == true)
    XCTAssertEqual(failed.diagnostic,"HTTP 401")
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
    app.aiEnabled = true
    app.aiClient = client()
    let doc = try ListingParser.parse(
      data: Data("AETERM,AELLTCD\n血小板升高,10019211".utf8), filename: "test.csv")
    try await app.startAudit(document: doc)
    let audit = try XCTUnwrap(app.audit)
    StubHTTP.reset(catalog + [ordinary(#"{"lltCode":"10051608","confidence":0.99,"rationale":"检查结果"}"#)])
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
    XCTAssertEqual(StubHTTP.bodies.count, 2)
    held.cancel()
    do { _ = try await held.value; XCTFail() } catch is CancellationError {}
    let result = try await queued.value
    #if INTERNAL_DGX
    XCTAssertEqual(result.models.count, 7)
    #else
    XCTAssertEqual(result.models, ["qwen"])
    #endif
    XCTAssertEqual(StubHTTP.bodies.count, 2)
  }

  func testRiskCannotAutoExportAfterKeywordRecall() async throws {
    let reader = try V22Tests().licensed()
    let run = try QuickCoding("血小板降低\n高钾\n恶心呕吐", reader: reader)
    let rows = try await run.run()
    for row in rows.prefix(2) {
      StubHTTP.reset(catalog + [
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
    app.aiEnabled = true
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

extension LLMClientTests {
  func testV24DamagedSubsetOnlyAndStablePrompt() async throws {
    let reader = try V22Tests().licensed()
    let run = try QuickCoding("血小板升高\n多处关节疼痛\n血小板降低",reader:reader)
    _ = try await run.run()
    let ids = await run.session.aiEligibleIDs
    XCTAssertEqual(ids.count,3)
    let first = #"{"items":[{"id":"3","lltCode":"99999999","confidence":0.9},{"id":"1","lltCode":"10051608","confidence":0.95},{"id":"2","keyword":"x","confidence":0.2},{"id":"2","keyword":"x","confidence":0.2}]}"#
    StubHTTP.reset(catalog + [ordinary(first),ordinary("bad"),ordinary("bad")])
    let result = try await run.session.supplementAI(client())
    XCTAssertEqual(result.metrics.splits,1)
    XCTAssertEqual(result.metrics.validationSplits,1)
    XCTAssertEqual(result.matched,1)
    XCTAssertEqual(result.failed,2)
    let packets = try StubHTTP.bodies.dropFirst().map { data -> [String] in
      let request = try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
      XCTAssertEqual(request["reasoning_effort"] as? String,"low")
      XCTAssertEqual(request["max_tokens"] as? Int,32_768)
      let messages = try XCTUnwrap(request["messages"] as? [[String:String]])
      XCTAssertEqual(messages.first?["content"],BatchScheduler.system + "\n" + LLMClient.efficientThinking)
      let raw = try XCTUnwrap(messages.last?["content"])
      let body = try XCTUnwrap(JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any])
      return try XCTUnwrap(body["items"] as? [[String:Any]]).compactMap { $0["id"] as? String }
    }
    XCTAssertEqual(packets.first,["1","2","3"])
    XCTAssertEqual(packets.dropFirst().flatMap { $0 }.sorted(),["2","3"])
  }

  #if INTERNAL_DGX
  func testV24ManualOnlyAndIncompleteCatalog() async throws {
    for model in ["lingsante","deepseek-x","glm","glm:fast","inkling"] {
      var preset = LLMPreset.dgx
      preset.model = model
      let ai = LLMClient(enabled:true,preset:preset,apiKey:"test",protocolClasses:[StubHTTP.self])
      StubHTTP.reset([])
      do { _ = try await ai.authorizeBatch(confirmed:false); XCTFail() }
      catch LLMClient.Failure.confirmation {}
      XCTAssertTrue(StubHTTP.bodies.isEmpty)
    }
    let raw = #"{"data":[{"id":"qwen","meta":{"llamaswap":{"type":"selector","targets":["DGX/q","other"]}}},{"id":"glm:fast","meta":{"llamaswap":{"type":"alias","modelID":"glm:fast"}}},{"id":"deepseek","status":{"value":"unloaded"},"meta":{"llamaswap":{"type":"model"}}}]}"#
    StubHTTP.reset([.body(200,"application/json",raw)])
    let states = try await client().probeCatalog().status
    XCTAssertEqual(states["qwen"],.unknown)
    XCTAssertEqual(states["glm:fast"],.unknown)
    XCTAssertEqual(states["deepseek"],.onDemandSwitch)
  }
  #endif
}

extension LLMClientTests {
  func testV24RetriesGatewayAndCapsSharedInflight() async throws {
    let reader = try V22Tests().licensed()
    let run = try QuickCoding("血小板升高",reader:reader)
    _ = try await run.run()
    let answer = packet(#"{"lltCode":"10051608","confidence":0.98}"#)
    StubHTTP.reset(catalog + [.body(503,"text/plain",""),.body(504,"text/plain",""),stream(answer)])
    let batch = try await run.session.supplementAI(client())
    XCTAssertEqual(batch.matched,1)
    XCTAssertEqual(batch.metrics.backoffs,2)
    XCTAssertEqual(batch.metrics.requestErrors,2)
    XCTAssertEqual(batch.metrics.packetMS.count,3)
    XCTAssertEqual(batch.metrics.firstTokenMS.count,1)
    XCTAssertEqual(Set(StubHTTP.bodies.dropFirst()).count,1)
    StubHTTP.reset(Array(repeating:.hold,count:7))
    let clients = (0..<7).map { _ in client() }
    let tasks = clients.map { ai in Task { try await ai.probeCatalog() } }
    for _ in 0..<100 where StubHTTP.bodies.count < 4 { try await Task.sleep(for:.milliseconds(5)) }
    try await Task.sleep(for:.milliseconds(40))
    XCTAssertEqual(StubHTTP.bodies.count,4)
    for task in tasks { task.cancel() }
    for task in tasks {
      do { _ = try await task.value; XCTFail() } catch is CancellationError {}
    }
  }
  #if INTERNAL_DGX
  func testV24OnDemandApprovalExpiresAndDeepseekUsesLow() async throws {
    var preset = LLMPreset.dgx
    preset.model = "deepseek"
    let ai = LLMClient(enabled:true,preset:preset,apiKey:"test",effort:"none",batchPolicy:.init(effort:.low),protocolClasses:[StubHTTP.self])
    let reader = try V22Tests().licensed()
    let run = try QuickCoding("血小板升高",reader:reader)
    _ = try await run.run()
    let response = packet(#"{"lltCode":"10051608","confidence":0.98}"#)
    let cold = #"{"data":[{"id":"deepseek","meta":{"llamaswap":{"type":"model"}},"status":{"value":"unloaded"}}]}"#
    StubHTTP.reset([.body(200,"application/json",cold),stream(response),.body(200,"application/json",cold)])
    do { _ = try await run.session.supplementAI(ai); XCTFail() } catch LLMClient.Failure.confirmation {}
    var task: Task<AIBatchResult,Error>?
    ai.withConfirmedLoad { task = Task { try await run.session.supplementAI(ai) } }
    let batch = try await task?.value
    XCTAssertEqual(batch?.matched,1)
    do { _ = try await ai.authorizeBatch(confirmed:false); XCTFail() } catch LLMClient.Failure.confirmation {}
    XCTAssertEqual(StubHTTP.bodies.count,3)
    let body = try XCTUnwrap(JSONSerialization.jsonObject(with:StubHTTP.bodies[1]) as? [String:Any])
    XCTAssertEqual(body["reasoning_effort"] as? String,"low")
    XCTAssertEqual(body["max_tokens"] as? Int,32_768)
    XCTAssertNil(body["chat_template_kwargs"])
  }
  #endif
}

extension LLMClientTests {
  func testCompactAnswersValidateIndividualIDs() {
    let data = #"{"3":null,"2":"关键词","1":["10051608",0.98],"4":["10000000",false],"5":["10000000",1.01],"6":["１２３４５６７８",1],"7":"10000000","8":[10000000,1],"9":["10000000",0.9,0]}"#
    let answers = BatchScheduler.answers(Data(data.utf8))
    XCTAssertEqual(answers.keys.sorted(), ["1", "2", "3"])
    XCTAssertEqual(answers["1"]?.lltCode, "10051608")
    XCTAssertEqual(answers["1"]?.confidence, 0.98)
    XCTAssertEqual(answers["2"]?.keyword, "关键词")
    XCTAssertNil(answers["3"]?.lltCode)
    XCTAssertNil(answers["3"]?.keyword)
    let duplicate = #"{"1":["10000000",1],"\u0031":null,"2":["10051608",1]}"#
    XCTAssertEqual(Array(BatchScheduler.answers(Data(duplicate.utf8)).keys), ["2"])
  }

  func testTruncatedBatchCountsTimingAndRetriesWithCompactFencedJSON() async throws {
    let run = try QuickCoding("血小板升高", reader: V22Tests().licensed())
    _ = try await run.run()
    let truncated = chunk(#"{"1":["10051608",1]}"#, finish: "length", sse: true)
    StubHTTP.reset(catalog + [
      .body(200, "text/event-stream", "data: \(truncated)\n\ndata: [DONE]\n\n"),
      stream("```json\n" + #"{"1":["10051608",0.98]}"# + "\n```"),
    ])
    let result = try await run.session.supplementAI(client())
    XCTAssertEqual(result.matched, 1)
    XCTAssertEqual(result.metrics.truncations, 1)
    XCTAssertEqual(result.metrics.splits, 1)
    XCTAssertEqual(result.metrics.validationSplits, 0)
    XCTAssertEqual(result.metrics.packetMS.count, 2)
    XCTAssertEqual(result.metrics.firstTokenMS.count, 2)
    let req = try XCTUnwrap(JSONSerialization.jsonObject(with: StubHTTP.bodies[1]) as? [String: Any])
    let messages = try XCTUnwrap(req["messages"] as? [[String: String]])
    let text = try XCTUnwrap(messages.last?["content"])
    let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    let rows = try XCTUnwrap(data["items"] as? [[String: Any]])
    let candidates = try XCTUnwrap(rows.first?["candidates"] as? [[String]])
    XCTAssertTrue((1...12).contains(candidates.count))
    XCTAssertTrue(candidates.allSatisfy { $0.count == 3 })
    XCTAssertEqual(req["reasoning_effort"] as? String, "low")
  }

  func testNonDGXQwenKeepsLowAndNullMeansManualReview() async throws {
    let run = try QuickCoding("血小板升高", reader: V22Tests().licensed())
    _ = try await run.run()
    let ai = LLMClient(enabled: true, preset: .init(name: "custom", baseURL: URL(string: "https://other.invalid/v1")!, model: "qwen"), apiKey: "test",
                       protocolClasses: [StubHTTP.self])
    StubHTTP.reset(catalog + [ordinary(#"{"1":null}"#)])
    let result = try await run.session.supplementAI(ai)
    XCTAssertEqual(result.skipped, 1)
    XCTAssertEqual(result.metrics.splits, 0)
    let req = try XCTUnwrap(JSONSerialization.jsonObject(with: StubHTTP.bodies[1]) as? [String: Any])
    XCTAssertEqual(req["reasoning_effort"] as? String, "low")
  }
}

extension LLMClientTests {
  func testBatchPolicyOverridesAndUserEffortBudgets() async throws {
    let cases: [(String, String?, AIBatchPolicy.Effort, String, Int)] = [
      ("qwen", nil, .automatic, "low", 32_768),
      ("qwen", "off", .automatic, "none", 32_768),
      ("qwen", "low", .automatic, "low", 32_768),
      ("qwen", "high", .automatic, "high", 65_536),
      ("qwen", "off", .xhigh, "xhigh", 65_536),
      ("qwen", "high", .none, "none", 32_768),
      ("deepseek", nil, .automatic, "low", 32_768),
      ("deepseek", "none", .automatic, "none", 32_768),
      ("deepseek", "low", .high, "high", 65_536),
      ("deepseek", nil, .xhigh, "max", 65_536),
    ]
    for (model, user, policy, wire, tokens) in cases {
      #if INTERNAL_DGX
      var preset = LLMPreset.dgx
      #else
      var preset = qwen
      #endif
      preset.model = model
      let ai = LLMClient(enabled: true, preset: preset, apiKey: "test", effort: user,
                         batchPolicy: .init(effort: policy), protocolClasses: [StubHTTP.self])
      StubHTTP.reset(catalog + [stream(#"{"1":null}"#)])
      let ticket = try await ai.authorizeBatch(confirmed: false)
      let response = await ai.packet("{}", ticket: ticket)
      _ = try response.result.get()
      let body = try XCTUnwrap(JSONSerialization.jsonObject(with: StubHTTP.bodies.last!) as? [String: Any])
      XCTAssertEqual(body["max_tokens"] as? Int, tokens)
      XCTAssertEqual(body["reasoning_effort"] as? String, wire)
      XCTAssertNil(body["chat_template_kwargs"])
      XCTAssertNil(body["repetition_penalty"])
    }
  }

  func testSingleReviewBudgetIndependentOfBatch() async throws {
    let reader = try V22Tests().licensed()
    var options = SearchOptions()
    options.levels = [.llt]
    let hits = SearchEngine(reader: reader).search("头痛", options: options).hits
    for (level, tokens) in [("none", 32_768), ("low", 32_768), ("high", 65_536), ("xhigh", 65_536)] {
      let ai = LLMClient(enabled: true, preset: qwen, apiKey: "test", effort: level,
                         batchPolicy: .init(effort: .low), protocolClasses: [StubHTTP.self])
      StubHTTP.reset(catalog + [ordinary(#"{"lltCode":"10019211","confidence":0.97}"#)])
      _ = try await ai.recommend(rawTerm: "头痛", domain: .ae, hits: hits, reader: reader)
      let body = try XCTUnwrap(JSONSerialization.jsonObject(with: StubHTTP.bodies.last!) as? [String: Any])
      XCTAssertEqual(body["max_tokens"] as? Int, tokens)
      XCTAssertEqual(body["reasoning_effort"] as? String, level)
    }
  }

  func testBatchSchedulingBoundsAndLongTerms() {
    let large = AIBatchPolicy(concurrency: 99, batchSize: 90)
    let small = AIBatchPolicy(concurrency: 0, batchSize: 0)
    for (model, minSize, maxSize) in [("deepseek", 6, 8), ("qwen", 12, 15)] {
      XCTAssertEqual(BatchScheduler(model: model, policy: large).width, 4)
      XCTAssertEqual(BatchScheduler(model: model, policy: small).width, 2)
      XCTAssertEqual(BatchScheduler(model: model, policy: large).size, maxSize)
      XCTAssertEqual(BatchScheduler(model: model, policy: small).size, minSize)
      XCTAssertEqual(BatchScheduler(model: model, policy: large, long: true).size, model == "deepseek" ? 6 : 10)
    }
    let custom = BatchScheduler(model: "deepseek", policy: .init(concurrency: 3, batchSize: 17))
    XCTAssertEqual(custom.limit, 3)
    XCTAssertEqual(custom.size, 8)
  }

  func testLongReasoningStreamCanExceedTwoMiB() async throws {
    let reasoning = String(repeating: "a", count: 8192)
    let line = "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"\(reasoning)\"}}]}\n\n"
    let end = chunk(#"{"1":null}"#, sse: true)
    let body = String(repeating: line, count: 260) + "data: \(end)\n\ndata: [DONE]\n\n"
    StubHTTP.reset(catalog + [.body(200, "text/event-stream", body)])
    let ai = client()
    let ticket = try await ai.authorizeBatch(confirmed: false)
    let response = await ai.packet("{}", ticket: ticket)
    XCTAssertEqual(try response.result.get(), Data(#"{"1":null}"#.utf8))
  }
}

extension LLMClientTests {
  #if INTERNAL_DGX
  func testQwenManualReviewRequiresCatalogAndSingleConfirmation() async throws {
    let ai = client(), reader = try V22Tests().licensed()
    let blocked = StubHTTP.Reply.body(200,"application/json",
      #"{"data":[{"id":"qwen","meta":{"llamaswap":{"type":"selector","targets":["DGX/q","external"]}},"status":{"value":"loaded"}}]}"#)
    let hits = SearchEngine(reader:reader).search("头痛").hits
    StubHTTP.reset([blocked,stream(#"{"lltCode":"10019211","confidence":0.98}"#),blocked])
    for confirmed in [false,true,false] {
      do {
        _ = try await ai.recommend(rawTerm:"头痛",domain:.ae,hits:hits,reader:reader,confirmedEviction:confirmed)
        XCTAssertTrue(confirmed)
      } catch LLMClient.Failure.confirmation { XCTAssertFalse(confirmed) }
    }
    XCTAssertEqual(StubHTTP.bodies.map(\.isEmpty),[true,false,true])
    StubHTTP.reset([stream(#"{"lltCode":"10019211","confidence":0.98}"#),blocked])
    var retry: Task<Void, Error>?
    ai.withConfirmedLoad {
      retry = Task {
        _ = try await ai.recommend(rawTerm:"头痛",domain:.ae,hits:hits,reader:reader)
        do {
          _ = try await ai.recommend(rawTerm:"头痛",domain:.ae,hits:hits,reader:reader)
          XCTFail("one approval must not allow a second inference")
        } catch LLMClient.Failure.confirmation {}
      }
    }
    try await retry?.value
    XCTAssertEqual(StubHTTP.bodies.map(\.isEmpty),[false,true])
  }
  #endif

  func testPrivacyHeadersCannotReachFacetsDraftOrInference() async throws {
    let headers = ["护照号码","身份证","姓名","护照","受试者首字母","电子信箱","邮箱","EMAIL","TEL","PHONE",
                   "INITIALS","SUBJECT / INITIALS","联络 / TEL","Patient_Name","E-mail","PASSPORT_NO","联系方式"]
    let mark = "SYNTHETICSECRET"
    let csv = (["AETERM"] + headers).joined(separator:",") + "\n血小板升高" + String(repeating:"," + mark,count:headers.count)
    let doc = try ListingParser.parse(data:Data(csv.utf8),filename:"privacy.csv")
    let listing = try ListingParser.extract(doc)
    let table = try XCTUnwrap(listing.sheetStore?.sheets.first)
    XCTAssertEqual(table.columns.count,headers.count + 1)
    for column in table.columns.dropFirst() {
      XCTAssertTrue(column.isSensitive,column.title)
      XCTAssertTrue(table.facets(for:column.key).values.isEmpty)
      XCTAssertEqual(table.rows[0].cells[column.index],"")
      XCTAssertThrowsError(try ListingParser.extract(doc, columnOverrides:[
        .init(sheetName:table.sheetName,columnIndex:column.index,codingType:.ae)]))
      XCTAssertThrowsError(try ListingParser.extract(doc,selectedMetaColumns:[
        .init(sheetName:table.sheetName,columnIndex:column.index)]))
    }
    XCTAssertTrue(table.rowIndices(search:mark).isEmpty)
    let reader = try V22Tests().licensed()
    let session = try CodingSession(listing:listing,reader:reader)
    try await session.suggestBatch()
    let draft = try await session.encodeDraftPack()
    XCTAssertFalse(String(decoding:draft,as:UTF8.self).contains(mark))
    StubHTTP.reset(catalog + [stream(#"{"1":null}"#)])
    _ = try await session.supplementAI(client())
    XCTAssertEqual(StubHTTP.bodies.map(\.isEmpty),[true,false])
    XCTAssertFalse(StubHTTP.bodies.contains { String(decoding:$0,as:UTF8.self).contains(mark) })
    for label in ["护照号码","受试者首字母","电子信箱","INITIALS","TEL","EMAIL","PHONE"] {
      XCTAssertFalse(sanitizedVerbatim("主诉，\(label):\(mark)").contains(mark))
    }
  }
}

extension LLMClientTests {
  private var cmsCatalog: StubHTTP.Reply {
    .body(200, "application/json",
      #"{"data":[{"id":"deepseek"},{"id":"glm-5.3-flash","status":"available"},{"id":"qwen"}]}"#)
  }

  private func checkFlashRequest(_ data: Data, effort: String) throws {
    let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertEqual(body["model"] as? String, "glm-5.3-flash")
    XCTAssertEqual(body["stream"] as? Bool, true)
    XCTAssertEqual(body["reasoning_effort"] as? String, effort)
    XCTAssertEqual(body["max_tokens"] as? Int, effort == "high" ? 65_536 : 32_768)
    for key in ["enable_thinking", "thinking", "chat_template_kwargs"] { XCTAssertNil(body[key]) }
  }

  func testCMSCatalogLockedEvenForConfirmedRequests() async throws {
    let key = UUID().uuidString
    for url in [LLMPreset.cms.baseURL, URL(string: "https://NEW-API.MEDIPORTAL.COM.CN./v1/")!] {
      var forbidden = LLMPreset.cms
      forbidden.baseURL = url
      forbidden.model = "deepseek"
      let ai = LLMClient(enabled: true, preset: forbidden, apiKey: key, protocolClasses: [StubHTTP.self])
      StubHTTP.reset([cmsCatalog])
      do { _ = try await ai.probeFirstToken(confirmedEviction: true); XCTFail() }
      catch LLMClient.Failure.modelMissing {}
      do { _ = try await ai.authorizeBatch(confirmed: true); XCTFail() }
      catch LLMClient.Failure.modelMissing {}
      XCTAssertTrue(StubHTTP.bodies.isEmpty)
    }
    let ai = LLMClient(enabled: true, apiKey: key, effort: "high", protocolClasses: [StubHTTP.self])
    StubHTTP.reset(catalog)
    do { _ = try await ai.probeFirstToken(); XCTFail() } catch LLMClient.Failure.modelMissing {}
    XCTAssertEqual(StubHTTP.bodies.count, 1)
    StubHTTP.reset([cmsCatalog, cmsCatalog, stream("OK")])
    let visible = try await ai.probeCatalog()
    XCTAssertEqual(visible.models, [LLMPreset.cmsModel])
    XCTAssertEqual(visible.status, [LLMPreset.cmsModel: .resident])
    guard case .success = try await ai.probeFirstToken() else { return XCTFail() }
    try checkFlashRequest(XCTUnwrap(StubHTTP.bodies.last), effort: "low")
  }

  func testCMSFlashWireEffortsSingleAndBatch() async throws {
    let reader = try V22Tests().licensed()
    var options = SearchOptions()
    options.levels = [.llt]
    let hits = SearchEngine(reader: reader).search("头痛", options: options).hits
    let cases: [(String?, AIBatchPolicy.Effort, String, String)] = [
      (nil, .automatic, "low", "low"), ("none", .none, "low", "low"),
      ("off", .automatic, "low", "low"), ("low", .high, "low", "high"),
      ("medium", .automatic, "medium", "medium"), ("high", .none, "high", "low"),
      ("xhigh", .medium, "high", "medium"), ("max", .xhigh, "high", "high"),
      ("minimal", .automatic, "low", "low")
    ]
    for (input, override, single, batch) in cases {
      let ai = LLMClient(enabled: true, apiKey: UUID().uuidString, effort: input,
                         batchPolicy: .init(effort: override), protocolClasses: [StubHTTP.self])
      StubHTTP.reset([cmsCatalog, ordinary(#"{"lltCode":"10019211","confidence":0.97}"#),
                      cmsCatalog, stream(#"{"1":null}"#)])
      _ = try await ai.recommend(rawTerm: "头痛", domain: .ae, hits: hits, reader: reader)
      try checkFlashRequest(XCTUnwrap(StubHTTP.bodies.last), effort: single)
      let ticket = try await ai.authorizeBatch(confirmed: false)
      _ = try await ai.packet("{}", ticket: ticket).result.get()
      try checkFlashRequest(XCTUnwrap(StubHTTP.bodies.last), effort: batch)
    }
  }

  func testCMSBatchTimeoutAndInvalidJSONBisectToSingletons() async throws {
    let policy = BatchScheduler(model: LLMPreset.cmsModel)
    XCTAssertEqual(policy.size, 6)
    XCTAssertEqual(policy.width, 4)
    XCTAssertEqual(BatchScheduler(model: LLMPreset.cmsModel, policy: .init(concurrency: 6)).width, 4)
    XCTAssertEqual(LLMClient().limits.total, 90)
    XCTAssertEqual(LLMClient().limits.idle, 45)
    #if INTERNAL_DGX
    XCTAssertGreaterThanOrEqual(LLMClient(preset: .dgx).limits.firstToken, 240)
    XCTAssertEqual(LLMClient(preset: .dgx).limits.idle, 60)
    #endif
    let text = (1...8).map { "合成待核词\($0)" }.joined(separator: "\n")
    let run = try QuickCoding(text, reader: V22Tests().licensed())
    _ = try await run.run()
    let ids = await run.session.aiEligibleIDs
    guard ids.count == 8 else { return XCTFail("Expected 8 eligible items, got \(ids.count)") }
    var limits = AITimeouts()
    limits.total = 0.25
    let ai = LLMClient(enabled: true, apiKey: UUID().uuidString, batchPolicy: .init(batchSize: 8), protocolClasses: [StubHTTP.self], timeouts: limits)
    StubHTTP.reset([cmsCatalog, .hold] + Array(repeating: ordinary("invalid"), count: 14))
    let result = try await run.session.supplementAI(ai)
    XCTAssertEqual(result.metrics.splits, 7)
    XCTAssertEqual(result.metrics.requestErrors, 1)
    XCTAssertEqual(result.failed, 8)
    let sizes = try StubHTTP.bodies.dropFirst().map { data -> Int in
      let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
      let messages = try XCTUnwrap(request["messages"] as? [[String:String]])
      let content = Data(try XCTUnwrap(messages.last?["content"]).utf8)
      let packet = try XCTUnwrap(JSONSerialization.jsonObject(with: content) as? [String: Any])
      return try XCTUnwrap(packet["items"] as? [[String:Any]]).count
    }
    XCTAssertEqual(sizes.sorted(), [1,1,1,1,1,1,1,1,2,2,2,2,4,4,8])
  }
}

extension LLMClientTests {
  func testCMSProbeRecoveryMatrix() async throws {
    let lost = StubHTTP.Reply.network(-1005)
    func event(_ text: String) -> StubHTTP.Reply { .body(200, "text/event-stream", "data: " + text) }
    let ok = event(chunk("OK", sse: true))
    let partial = event(#"{"choices":[{"delta":{"reasoning_content":"a"}}]}"#)
    let cases: [([StubHTTP.Reply], Bool)] = [
      ([lost,cmsCatalog,ok],true), ([cmsCatalog,lost,ok],true),
      ([cmsCatalog,partial,ok],true), ([cmsCatalog,.body(503,"",""),ok],true),
      ([cmsCatalog,lost,lost],false), ([cmsCatalog,.body(401,"","")],false),
      ([cmsCatalog,event(chunk("<think>a</think>  ",sse:true))],false),
      ([cmsCatalog,event(chunk("a",finish:"length",sse:true))],false),
      ([cmsCatalog,event("[DONE]")],false), ([cmsCatalog,.network(-1202)],false),
      ([cmsCatalog,.body(429,"","")],false), ([cmsCatalog,.network(-999)],false),
      ([cmsCatalog,.body(502,"",""),ok],true), ([cmsCatalog,.body(504,"",""),ok],true),
      ([cmsCatalog,event(#"{"choices":[{"delta":{"reasoning_content":"a"},"finish_reason":"stop"}]}"#)],false)
    ]
    for (i, pair) in cases.enumerated() {
      StubHTTP.reset(pair.0)
      let client = LLMClient(enabled: true, apiKey: "test", protocolClasses: [StubHTTP.self])
      do {
        guard case .success = try await client.probeConnection() else { return XCTFail() }
        XCTAssertTrue(pair.1,"case \(i)")
        let diagnostic = await client.lastProbe
        XCTAssertEqual(diagnostic?.visibleCharacters,2)
        XCTAssertEqual(diagnostic?.stopped,true)
      } catch { XCTAssertFalse(pair.1,"case \(i)") }
      XCTAssertEqual(StubHTTP.bodies.count,pair.0.count,"case \(i)")
      for body in StubHTTP.bodies where !body.isEmpty {
        try checkFlashRequest(body, effort:"low")
        XCTAssertEqual(String(decoding:body,as:UTF8.self).components(separatedBy:LLMClient.efficientThinking).count,2)
      }
    }
  }
}

#if INTERNAL_DGX
private actor StubJudge: Stage1CandidateJudge {
  let pause:Duration, advice:Advice
  var calls = 0
  init(_ pause:Duration = .zero, _ advice:Advice = .accept) { self.pause = pause; self.advice = advice }
  func judge(_ items:[JudgeItem]) async throws -> [Judgement] {
    calls += 1
    try await Task.sleep(for:pause)
    return items.map { item in
      var scores = Dictionary(uniqueKeysWithValues:item.candidates.map { ($0.code,0.1) })
      scores[10051608] = 0.99
      return .init(id:item.id,scores:scores,confidence:0.99,margin:0.89,advice:advice)
    }
  }
}
#endif

extension LLMClientTests {
  @MainActor func testOverlapAndTailFlushWhileFirstRoundStillRunning() async throws {
    let run = try QuickCoding((1...13).map { "待确认表述\($0)" }.joined(separator:"\n"),reader:V22Tests().licensed())
    _ = try await run.run()
    let client = LLMClient(enabled:true,apiKey:"unit",protocolClasses:[StubHTTP.self])
    StubHTTP.reset([cmsCatalog]+Array(repeating:.roundTrip,count:6))
    var times = [Double](), counts = [Int]()
    let result = try await run.session.supplementAI(client,onBatch:{ deltas,progress in
      if !deltas.isEmpty { times.append(progress.elapsedSeconds); counts.append(deltas.count) }
    })
    XCTAssertEqual(result.metrics.firstPackets,3)
    XCTAssertEqual(result.metrics.secondPackets,3)
    XCTAssertEqual(counts,[6,6,1])
    if times.count == 3 {
      XCTAssertLessThan(times[0],0.5)
      XCTAssertLessThan(times[1]-times[0],0.32)
      XCTAssertGreaterThan(times[2],0.95)
    }
  }

  #if INTERNAL_DGX
  func testJudgeBypassMarginTimeoutAndCancellation() async throws {
    let reader = try V22Tests().licensed(), identity = DictionaryIdentity(reader:reader)
    let calibration = TwoStageCodingOrchestrator.Calibration(dictionary:identity,confidence:0.95,margin:0.5)
    let judge = StubJudge()
    let items = [JudgeItem(id:"1",term:"x",domain:.ae,candidates:[
      Candidate(code:10051608,name:"a",pt:"b"),Candidate(code:10019211,name:"b",pt:"a")])]
    for client in [LLMClient(),LLMClient(enabled:true,preset:.init(name:"自定义",baseURL:URL(string:"https://example.org/v1")!,model:"a"),apiKey:"test")] {
      let pipeline = TwoStageCodingOrchestrator(stage2:client,endpointID:.dgx,stage1:judge,calibration:calibration,internalOptIn:true)
      let choices = try await pipeline.select(items,dictionary:identity)
      XCTAssertTrue(choices.isEmpty)
    }
    for preset in [LLMPreset.cms, .dgx] {
      let custom = TwoStageCodingOrchestrator(stage2:LLMClient(enabled:true,preset:preset,apiKey:"test"),
          endpointID:.custom,stage1:judge,calibration:calibration,internalOptIn:true)
      let choices = try await custom.select(items,dictionary:identity)
      XCTAssertTrue(choices.isEmpty)
    }
    let count = await judge.calls
    XCTAssertEqual(count,0)
    for stub in [judge,StubJudge(.seconds(3)),StubJudge(.zero,.review)] {
      let pipeline = TwoStageCodingOrchestrator(stage2:client(),endpointID:.dgx,stage1:stub,calibration:calibration,
                                                internalOptIn:true,timeout:.milliseconds(50))
      let choices = try await pipeline.select(items,dictionary:identity)
      XCTAssertEqual(choices["1"],stub === judge ? 10051608 : nil)
    }
    let slow = TwoStageCodingOrchestrator(stage2:client(),endpointID:.dgx,stage1:StubJudge(.seconds(3)),
                                          calibration:calibration,internalOptIn:true)
    let task = Task { try await slow.select(items,dictionary:identity) }
    try await Task.sleep(for:.milliseconds(25))
    task.cancel()
    do { _ = try await task.value; XCTFail() } catch is CancellationError {}
  }

  func testJudgeNeverOverridesManualAndGrayGoesToLLM() async throws {
    let reader = try V22Tests().licensed()
    let calibration = TwoStageCodingOrchestrator.Calibration(dictionary:.init(reader:reader),confidence:0.95,margin:0.5)
    for manual in [false,true] {
      let run = try QuickCoding("血小板升高",reader:reader)
      _ = try await run.run()
      let ai = client(), judge = StubJudge(.milliseconds(200),.review)
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,stage1:judge,calibration:calibration,internalOptIn:true)
      StubHTTP.reset(catalog+[ordinary(#"{"1":["10051608",0.98]}"#)])
      let work = Task { try await run.session.supplementAI(ai,pipeline:pipeline) }
      if manual {
        for _ in 0..<100 where await judge.calls == 0 { try await Task.sleep(for:.milliseconds(2)) }
        let id = await run.session.snapshot().items[0].term.id
        try await run.session.applyDecision(termID:id,input:.init(state:.querySplit))
      }
      let result = try await work.value
      let rows = await run.rows()
      XCTAssertEqual(rows.first?.status,manual ? .query : .matched)
      XCTAssertEqual(result.metrics.firstPackets,manual ? 0 : 1)
    }
  }
  #endif
}

extension LLMClientTests {
  @MainActor func testSkippedFirstFailedSecondAndExactRetry() async throws {
    let reader = try V22Tests().licensed()
    let dir = CodingEngineTests().root()
    defer { try? FileManager.default.removeItem(at:dir) }
    let app = AppState(prefsStore:.init(ephemeral:true),cache:dir)
    app.activeReader = reader
    app.aiEnabled = true
    app.aiClient = client()
    let run = try QuickCoding("血小板升高\n多处关节疼痛",reader:reader)
    _ = try await run.run()
    let ids = await run.session.aiEligibleIDs
    XCTAssertEqual(ids.count,2)
    try app.installCoding(run.session,count:2)
    await app.coding.refreshFromSession(reader:reader)
    StubHTTP.reset(catalog+[ordinary(#"{"1":null,"2":["99999999",0.95]}"#),ordinary(#"{"2":["99999999",0.95]}"#)])
    let result = try await run.session.supplementAI(app.aiClient)
    XCTAssertEqual(result.failedIDs,[ids[1]])
    XCTAssertEqual(result.skippedIDs,[ids[0]])
    app.coding.recordAIBatchOutcome(batch:result,eligibleBefore:ids)
    XCTAssertEqual(app.coding.lastAIBatchFailedIDs,[ids[1]])
    XCTAssertEqual(app.coding.lastAIBatchSkippedIDs,[ids[0]])
    StubHTTP.reset(catalog+[ordinary(#"{"1":null}"#)])
    await app.retryFailedAIBatch()
    XCTAssertEqual(app.lastAIBatch?.skippedIDs,[ids[1]])
    XCTAssertEqual(StubHTTP.bodies.count,2)
  }
}

#if INTERNAL_DGX
extension LLMClientTests {
  private func clefAnswer(_ valid: Double, _ split: Double) -> String {
    #"{"answers":{"M1_valid":{"type":"noul","noul":\#(valid)},"M1_split":{"type":"noul","noul":\#(split)}}}"#
  }

  private func choiceAnswer(_ winner:String = "A", _ confidence:Double = 0.90,
                            _ split:Double = 0.10, count:Int = 5) -> String {
    var probs = Dictionary(uniqueKeysWithValues:["A","B","C","D","E"].prefix(count).map { ($0,0.0) })
    probs["NONE"] = 0
    probs[winner] = confidence
    probs[winner == "NONE" ? "B":"NONE"] = 1 - confidence
    let question: [String:Any] = ["type":"choice","probabilities":probs,"choice":winner,"confidence":confidence]
    let answers: [String:Any] = ["M1_choice":question,"M1_split":["type":"noul","noul":split] as [String:Any]]
    return String(decoding:try! JSONSerialization.data(withJSONObject:["answers":answers]),as:UTF8.self)
  }

  func testClefCalibratedBoundariesAndPacketPrivacy() throws {
    let first = Candidate(code:10019211,name:"头痛",pt:"头痛")
    let item = JudgeItem(id:"private-id",term:"头疼",domain:.ae,
                         candidates:[first])
    for (valid, split, accepted) in [(0.899,0.100,false),(0.900,0.100,true),(0.900,0.101,false),(1,0,true)] {
      let result = try Clef2Stage1Judge.decode(Data(clefAnswer(valid,split).utf8),items:[item])
      XCTAssertEqual(result.first?.advice == .accept,accepted)
    }
    for malformed in [clefAnswer(1.1,0),clefAnswer(1,-0.01),clefAnswer(1,0).replacingOccurrences(of:"1.0",with:"true"),
                      clefAnswer(1,0).replacingOccurrences(of:"M1_split",with:"M2_split"),"{}"] {
      XCTAssertThrowsError(try Clef2Stage1Judge.decode(Data(malformed.utf8),items:[item]))
    }
    let body = try Clef2Stage1Judge.body(Array(repeating:item,count:16))
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with:body) as? [String:Any])
    XCTAssertEqual(object["model"] as? String,"clef-2")
    XCTAssertEqual((object["questions"] as? [String:Any])?.count,32)
    XCTAssertLessThan(body.count,16_384)
    let text = String(decoding:body,as:UTF8.self)
    XCTAssertFalse(text.contains(item.id))
    XCTAssertFalse(text.contains("恶心"))
    XCTAssertThrowsError(try Clef2Stage1Judge.body(Array(repeating:item,count:17)))
    XCTAssertThrowsError(try Clef2Stage1Judge.body([.init(id:"1",term:"姓名：测试",domain:.ae,candidates:[first])]))
    XCTAssertThrowsError(try Clef2Stage1Judge.body([.init(id:"1",term:String(repeating:"长",count:6000),domain:.ae,candidates:[first])]))
  }

  func testClefOfflineTimeoutMalformedGrayAndAccepted() async throws {
    let reader = try V22Tests().licensed()
    let replies: [StubHTTP.Reply] = [.network(-1009),.network(-1001),.hold,.body(503,"application/json","{}"),
      .body(200,"application/json","{}"),.body(200,"application/json",clefAnswer(0.899,0.101)),
      .body(200,"application/json",clefAnswer(0.900,0.100))]
    for (index, reply) in replies.enumerated() {
      let run = try QuickCoding("血小板升高",reader:reader)
      _ = try await run.run()
      let ai = client()
      let judge = Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self])
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,stage1:judge,
        internalOptIn:true,timeout:index == 2 ? .milliseconds(100) : .seconds(2))
      StubHTTP.reset(catalog+[reply,ordinary(#"{"1":["10051608",0.98]}"#)])
      let result = try await run.session.supplementAI(ai,pipeline:pipeline)
      XCTAssertEqual(result.metrics.stage1Packets,1)
      XCTAssertEqual(result.metrics.stage1Fallback,index < 5)
      XCTAssertEqual(result.metrics.stage1FastPass,index == 6 ? 1 : 0)
      if index == 6 {
        let id = await run.session.snapshot().items[0].term.id
        let detail = try await run.session.detail(id:id)
        XCTAssertEqual(detail.ai?.confidence,0.900)
        XCTAssertEqual(detail.ai?.modelName,"快速初判")
        XCTAssertEqual(detail.summary.source,"快速匹配")
      }
      XCTAssertEqual(result.metrics.firstPackets,index == 6 ? 0 : 1)
      XCTAssertNil(result.firstError)
      XCTAssertEqual(result.failed,0)
      XCTAssertEqual(result.matched,1)
    }
  }

  @MainActor func testFastTriagePreferenceAndNoProbeOnCustomOrExternal() async throws {
    let root = CodingEngineTests().root()
    defer { try? FileManager.default.removeItem(at:root) }
    StubHTTP.reset([])
    let resolver = CredentialResolver(file:root,environment:["CMS_SMK_API_KEY":"test","DGX_HOME_API_KEY":"test"],lookup:{_ in nil})
    let app = AppState(prefsStore:.init(ephemeral:true),cache:root,credentialResolver:resolver)
    XCTAssertTrue(app.enableFastTriage)
    XCTAssertNotNil(app.candidatePipeline)
    app.enableFastTriage = false
    XCTAssertNil(app.candidatePipeline)
    app.endpointID = .dgx
    XCTAssertFalse(app.enableFastTriage)
    app.enableFastTriage = true
    app.endpointID = .custom
    app.aiCustomURL = LLMPreset.cms.baseURL.absoluteString
    app.aiApiKey = "test"
    XCTAssertFalse(app.enableFastTriage)
    XCTAssertNil(app.candidatePipeline)
    app.endpointID = .cms
    XCTAssertTrue(app.enableFastTriage)
    app.aiEnabled = false
    XCTAssertNil(app.candidatePipeline)
    let dgx = resolver.resolve(.dgx)
    XCTAssertNil(TwoStageCodingOrchestrator.fastTriage(stage2:client(),endpointID:.dgx,credential:dgx,enabled:true,external:true))
    XCTAssertNil(TwoStageCodingOrchestrator.fastTriage(stage2:client(),endpointID:.custom,credential:dgx,enabled:true))
    let missing = CredentialResolver(file:root,environment:[:],lookup:{_ in nil}).resolve(.dgx)
    XCTAssertNil(TwoStageCodingOrchestrator.fastTriage(stage2:client(),endpointID:.dgx,credential:missing,enabled:true))
    XCTAssertTrue(StubHTTP.bodies.isEmpty)
    var prefs = try JSONDecoder().decode(StoredPreferences.self,from:Data("{}".utf8))
    XCTAssertNil(prefs.enableFastTriage)
    prefs.enableFastTriage = false
    let data = try JSONEncoder().encode(prefs)
    XCTAssertEqual(try JSONDecoder().decode(StoredPreferences.self,from:data).enableFastTriage,false)
  }
}

extension LLMClientTests {
  func testChoiceMarginIncludesNoneAndWinnersAreMappedByRank() async throws {
    let reader = try V22Tests().licensed()
    let item = JudgeItem(id:"private",term:"头痛",domain:.ae,candidates:(1...7).map {
      Candidate(code:UInt32($0),name:"候选\($0)",pt:"上位\($0)")
    })
    let judge = Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self])
    let pipeline = TwoStageCodingOrchestrator(stage2:client(),endpointID:.dgx,stage1:judge,internalOptIn:true)
    for (label,confidence,split,accepted) in [("NONE",0.99,0.01,false),("A",0.89,0.01,false),
      ("B",0.895,0.10,false),("C",0.99,0.11,false),("E",0.90,0.10,true)] {
      let reply = choiceAnswer(label,confidence,split)
      let result = try Clef2Stage1Judge.decode(Data(reply.utf8),items:[item])[0]
      XCTAssertEqual(result.advice == .accept,accepted)
      XCTAssertEqual(result.margin,2*confidence-1,accuracy:0.000001)
      StubHTTP.reset([.body(200,"application/json",reply)])
      let codes = try await pipeline.select([item],dictionary:.init(reader:reader))
      XCTAssertEqual(codes["private"],accepted ? 5:nil)
    }
    let body = String(decoding:try Clef2Stage1Judge.body([item]),as:UTF8.self)
    XCTAssertTrue(body.contains("候选5") && body.contains("NONE"))
    XCTAssertFalse(body.contains("候选6") || body.contains("private"))
    for bad in [choiceAnswer(count:4),choiceAnswer().replacingOccurrences(of:"NONE",with:"other"),
                choiceAnswer().replacingOccurrences(of:"\"choice\":\"A\"",with:"\"choice\":\"C\"")] {
      XCTAssertThrowsError(try Clef2Stage1Judge.decode(Data(bad.utf8),items:[item]))
    }
  }

  func testNarrativeHintsPreserveVerbatimAndStageZero() async throws {
    let reader = try V22Tests().licensed()
    for prefix in ["2018年","2020-05","2021.3","10年前","约3年前","既往","既往有","诊断为"] {
      XCTAssertTrue(NarrativeRecall.phrases(prefix+"头痛病史（1级）").contains("头痛"))
    }
    XCTAssertTrue(NarrativeRecall.phrases("既往因外伤行缝合术(门诊)").contains("缝合术"))
    for raw in ["否认头痛（既往）","无头痛病史","术后头痛","头痛伴恶心","曾行手术后仍有疼痛"] {
      let item = JudgeItem(id:"id",term:raw,domain:.mh,candidates:[.init(code:10019211,name:"头痛",pt:"头痛")])
      let root = try XCTUnwrap(JSONSerialization.jsonObject(with:Clef2Stage1Judge.body([item])) as? [String:Any])
      let state = try XCTUnwrap(root["state"] as? [String:Any])
      let record = try XCTUnwrap((state["records"] as? [[String:String]])?.first)
      XCTAssertEqual(record["verbatim"],raw)
      XCTAssertEqual(record["domain"],"MH")
    }
    let raw = "既往有头痛病史（既往）"
    let run = try QuickCoding(raw,domain:.mh,reader:reader)
    let local = try await run.run()
    XCTAssertEqual(local[0].triage,.aiPending)
    let snap = await run.session.snapshot()
    XCTAssertTrue(snap.items[0].suggestion!.hits.isEmpty)
    let ai = client()
    let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,
      stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
    StubHTTP.reset(catalog+[.body(200,"application/json",clefAnswer(0.90,0.10))])
    let result = try await run.session.supplementAI(ai,pipeline:pipeline)
    XCTAssertEqual(result.metrics.narrativeRecovered,1)
    XCTAssertEqual(result.metrics.firstPackets,0)
    let detail = try await run.session.detail(id:local[0].id)
    XCTAssertEqual(detail.ai?.fastEvidence?.origin,.narrative)
    XCTAssertEqual(detail.summary.llt?.code,10019211)
    XCTAssertTrue(String(decoding:StubHTTP.bodies[1],as:UTF8.self).contains(raw))
  }

  func testRecallClefCutsSecondRoundAndNeverOverridesManualFlags() async throws {
    let reader = try V22Tests().licensed()
    for flag in ["", "needs_split","uncertain","manual_review","needs_review","compound"] {
      let run = try QuickCoding("XX甲乙丙丁",reader:reader)
      _ = try await run.run()
      let ai = client()
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,
        stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
      let json = flag.isEmpty ? #"{"1":"头痛"}"# : #"{"1":{"keyword":"头痛","\#(flag)":true}}"#
      StubHTTP.reset(catalog+[ordinary(json),.body(200,"application/json",clefAnswer(0.90,0.10))])
      let result = try await run.session.supplementAI(ai,pipeline:pipeline)
      XCTAssertEqual(result.metrics.secondPackets,0)
      XCTAssertEqual(result.metrics.keywordItems,flag.isEmpty ? 1:0)
      XCTAssertEqual(result.metrics.manualHolds,flag.isEmpty ? 0:1)
      XCTAssertEqual(result.matched,flag.isEmpty ? 1:0)
      let rows = await run.rows()
      if flag.isEmpty {
        XCTAssertTrue(String(decoding:StubHTTP.bodies.last!,as:UTF8.self).contains("XX甲乙丙丁"))
        XCTAssertEqual(rows.first?.llt?.code,10019211)
      } else {
        XCTAssertEqual(StubHTTP.bodies.count,2)
        XCTAssertEqual(rows.first?.risk,.p1)
        XCTAssertNil(rows.first?.llt)
        let remaining = await run.session.aiEligibleIDs
        XCTAssertTrue(remaining.isEmpty)
      }
    }
    let envelope = #"{"items":[{"id":"1","keyword":"头痛","confidence":1,"needs_split":true}]}"#
    XCTAssertNotNil(BatchScheduler.answers(Data(envelope.utf8))["1"]?.hold)
  }

  func testClefBypassFallsBackAndNoFalsePassOnCompoundOrDryEye() async throws {
    let reader = try V22Tests().licensed()
    for custom in [false,true] {
      let run = try QuickCoding("XX甲乙丙丁",reader:reader)
      _ = try await run.run()
      let ai = client()
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:custom ? .custom:.dgx,
        stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:custom)
      StubHTTP.reset(catalog+[ordinary(#"{"1":"头痛"}"#),ordinary(#"{"1":["10019211",0.95]}"#)])
      let result = try await run.session.supplementAI(ai,pipeline:pipeline)
      XCTAssertEqual(result.metrics.stage1Packets,0)
      XCTAssertEqual(result.metrics.secondPackets,1)
      XCTAssertEqual(result.matched,1)
      XCTAssertFalse(StubHTTP.bodies.contains { String(decoding:$0,as:UTF8.self).contains("clef-2") })
    }
    let compound = try QuickCoding("头痛伴恶心",reader:reader)
    let row = try await compound.run()[0]
    XCTAssertEqual(row.triage,.manualAttention)
    let dry = JudgeItem(id:"1",term:"干眼综合征",domain:.mh,candidates:[.init(code:1,name:"干燥性角膜炎",pt:"干燥性角膜炎")])
    XCTAssertEqual(try Clef2Stage1Judge.decode(Data(clefAnswer(0.7753,0).utf8),items:[dry])[0].advice,.review)
    let risk = try QuickCoding("否认头痛",reader:reader)
    _ = try await risk.run()
    let ai = client()
    let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,
      stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
    StubHTTP.reset(catalog+[ordinary(#"{"1":"头痛"}"#),.body(200,"application/json",clefAnswer(0.90,0.10)),ordinary(#"{"1":null}"#)])
    let result = try await risk.session.supplementAI(ai,pipeline:pipeline)
    XCTAssertEqual(result.metrics.stage1FastPass,0)
    XCTAssertEqual(result.matched,0)
  }
}
#endif

extension LLMClientTests {
  func testQualifierLossCannotPassEitherAIPipeline() {
    for (raw,llt,pt) in [
      ("指标升高","指标","血指标"),("指标升高","指标阳性","血指标阳性"),
      ("指标降低","指标","指标升高"),("细胞升高","细胞绝对计数升高","细胞升高"),
      ("左侧疼痛","疼痛","疼痛"),("术后疼痛","疼痛","疼痛"),("疼痛加重","疼痛","疼痛"),
      ("无明显异常","异常","异常"),("术后无疼痛","术后疼痛","疼痛")
    ] {
      XCTAssertFalse(ClinicalLinguistics.preservesQualifiers(raw,llt:llt,pt:pt,english:[]))
    }
    XCTAssertTrue(ClinicalLinguistics.preservesQualifiers("指标升高",llt:"指标高",pt:"指标升高",english:[]))
  }

  #if INTERNAL_DGX
  func testClefKeywordGrayOrUnavailableOnlyThenUsesCMSRoundTwo() async throws {
    let reader = try V22Tests().licensed()
    for reply in [StubHTTP.Reply.network(-1009),.body(200,"application/json",clefAnswer(0.89,0.11))] {
      let run = try QuickCoding("XX甲乙丙丁",reader:reader)
      _ = try await run.run()
      let ai = LLMClient(enabled:true,preset:.cms,apiKey:"test",protocolClasses:[StubHTTP.self])
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.cms,
        stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
      StubHTTP.reset([cmsCatalog,ordinary(#"{"1":"头痛"}"#),reply,ordinary(#"{"1":["10019211",0.95]}"#)])
      let result = try await run.session.supplementAI(ai,pipeline:pipeline)
      XCTAssertEqual(result.metrics.keywordPackets,1)
      XCTAssertEqual(result.metrics.stage1FastPass,0)
      XCTAssertEqual(result.metrics.firstPackets,1)
      XCTAssertEqual(result.metrics.secondPackets,1)
      XCTAssertEqual(result.matched,1)
      XCTAssertNil(result.firstError)
    }
  }
  #endif
}

extension LLMClientTests {
  #if INTERNAL_DGX
  func testHybridTopOnePassSplitOrDistinctPTChoice() async throws {
    let reader = try V22Tests().licensed()
    for (valid,split,winner,accepted) in [
      (0.90,0.10,"",true), (0.899,0.101,"",false), (0.95,0.11,"",false),
      (0.899,0.10,"A",true), (0.899,0.10,"NONE",false)
    ] {
      let run = try QuickCoding("血小板升高",reader:reader)
      _ = try await run.run()
      let ai = client()
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,
        stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
      var replies = catalog + [.body(200,"application/json",clefAnswer(valid,split))]
      if !winner.isEmpty { replies.append(.body(200,"application/json",choiceAnswer(winner))) }
      if !accepted { replies.append(ordinary(#"{"1":null}"#)) }
      StubHTTP.reset(replies)
      let result = try await run.session.supplementAI(ai,pipeline:pipeline)
      let m = result.metrics
      XCTAssertFalse(m.stage1Fallback)
      XCTAssertEqual(m.initialTop.items,1)
      XCTAssertEqual(m.initialTop.passed,accepted && winner.isEmpty ? 1:0)
      XCTAssertEqual(m.initialChoice.packets,winner.isEmpty ? 0:1)
      XCTAssertEqual(m.initialChoice.passed,winner == "A" ? 1:0)
      XCTAssertEqual(m.firstItems,accepted ? 0:1)
      XCTAssertEqual(result.matched,accepted ? 1:0)
      let bodies = StubHTTP.bodies.map { String(decoding:$0,as:UTF8.self) }
      XCTAssertTrue(bodies[1].contains("M1_valid"))
      XCTAssertFalse(bodies[1].contains("NONE"))
      XCTAssertEqual(bodies.filter { $0.contains("M1_choice") }.count,winner.isEmpty ? 0:1)
      if !winner.isEmpty {
        let snap = await run.session.snapshot()
        let terms = try XCTUnwrap(snap.items[0].suggestion).hits.map(\.term).filter(\.current)
        let candidates = terms.map { Candidate(code:$0.code,name:$0.zh,pt:"same label") }
        let reps = Clef2Stage1Judge.representatives(candidates,reader:reader)
        XCTAssertEqual(reps.map(\.code),[10051608,10035518,10035515,10060219,10055052])
        for rep in reps { XCTAssertTrue(bodies[2].contains("LLT "+rep.name+"（")) }
        // Distinct LLT codes can have identical Chinese names. Send that PT exactly once.
        XCTAssertEqual(terms[0].parentPT,terms[1].parentPT)
        XCTAssertEqual(bodies[2].components(separatedBy:"LLT "+terms[0].zh+"（").count-1,1)
      }
    }
  }

  func testHybridKeywordSingleSynonymAndDistinctConcepts() async throws {
    let reader = try V22Tests().licensed()
    for (keyword,distinct) in [("一度阴道脱垂",1),("食欲减退",1),("头痛",4)] {
      let run = try QuickCoding("XX甲乙丙丁",domain:.mh,reader:reader)
      _ = try await run.run()
      let ai = client()
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,
        stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
      let last = distinct == 1 ? ordinary(#"{"1":null}"#)
        : .body(200,"application/json",choiceAnswer(count:distinct))
      StubHTTP.reset(catalog+[ordinary(#"{"1":"\#(keyword)"}"#),.body(200,"application/json",clefAnswer(0.89,0.10)),last])
      let r = try await run.session.supplementAI(ai,pipeline:pipeline)
      XCTAssertFalse(r.metrics.stage1Fallback)
      XCTAssertEqual(r.metrics.recalledTop.items,1)
      XCTAssertEqual(r.metrics.recalledTop.samePTSkipped,keyword == "一度阴道脱垂" ? 1:0)
      XCTAssertEqual(r.metrics.recalledTop.singleSkipped,keyword == "食欲减退" ? 1:0)
      XCTAssertEqual(r.metrics.recalledChoice.passed,distinct == 1 ? 0:1)
      XCTAssertEqual(r.metrics.secondItems,distinct == 1 ? 1:0)
      let bodies = StubHTTP.bodies.map { String(decoding:$0,as:UTF8.self) }
      XCTAssertEqual(bodies.filter { $0.contains("M1_choice") }.count,distinct == 1 ? 0:1)
      for body in bodies where body.contains("clef-2") {
        XCTAssertTrue(body.contains(#""verbatim":"XX甲乙丙丁""#))
        XCTAssertTrue(body.contains(#""domain":"MH""#))
      }
    }
  }
  #endif

  func testTemporalSiteAndRateGuards() {
    func passes(_ raw:String,_ name:String,_ domain:CodingType = .ae,_ english:String = "") -> Bool {
      ClinicalLinguistics.preservesQualifiers(raw,llt:name,pt:name,english:[english],domain:domain)
    }
    XCTAssertFalse(passes("带状疱疹性神经痛","带状疱疹后神经痛"))
    for tag in ["术后","产后","餐后","用药后","感染后","创伤后"] {
      XCTAssertFalse(passes("疼痛",tag+"疼痛"))
      XCTAssertTrue(passes(tag+"疼痛",tag+"疼痛"))
    }
    for tag in ["post-herpetic","postherpetic","postoperative","postpartum"] {
      XCTAssertFalse(passes("疼痛","疼痛",.mh,tag+" pain"))
      XCTAssertTrue(passes(tag+" pain","疼痛",.mh,tag+" pain"))
    }
    XCTAssertTrue(passes("后背疼痛","后背疼痛"))
    XCTAssertFalse(passes("液氮冷冻","皮肤冷冻治疗",.pr))
    XCTAssertFalse(passes("液氮冷冻","皮肤冷冻治疗"))
    XCTAssertFalse(passes("清创","眼部清创",.pr))
    XCTAssertTrue(passes("皮肤液氮冷冻","皮肤冷冻治疗",.pr))
    for unit in ["千分率","‰","比例","比率","比值","百分比","%"] {
      XCTAssertFalse(passes("网织红细胞"+unit+"下降","网织红细胞计数降低"))
      XCTAssertTrue(passes("网织红细胞"+unit+"下降","网织红细胞"+unit+"降低"))
    }
    XCTAssertTrue(passes("网织红细胞计数下降","网织红细胞计数降低"))
  }
}

#if INTERNAL_DGX
extension LLMClientTests {
  func testInitialSamePTBypassAndChoiceFailureDrain() async throws {
    let reader = try V22Tests().licensed()
    for same in [true,false] {
      let run = try QuickCoding(same ? "一度阴道脱垂症":"血小板升高",reader:reader)
      _ = try await run.run()
      let ai = client()
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,
        stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
      var replies = catalog + [.body(200,"application/json",clefAnswer(0.899,0.10))]
      if !same { replies.append(.network(-1009)) }
      StubHTTP.reset(replies + [ordinary(#"{"1":null}"#)])
      let r = try await run.session.supplementAI(ai,pipeline:pipeline)
      XCTAssertEqual(r.metrics.initialTop.samePTSkipped,same ? 1:0)
      XCTAssertEqual(r.metrics.initialChoice.items,same ? 0:1)
      XCTAssertEqual(r.metrics.stage1Fallback,!same)
      XCTAssertEqual(r.metrics.firstItems,1)
      XCTAssertEqual(r.metrics.firstPackets,1)
      XCTAssertEqual(r.failed,0)
      XCTAssertEqual(r.skipped,1)
      XCTAssertEqual(StubHTTP.bodies.filter { String(decoding:$0,as:UTF8.self).contains("M1_choice") }.count,same ? 0:1)
    }
  }

  func testHighConfidenceCannotOverrideSiteOrRateOnKeywordRecall() async throws {
    let reader = try V22Tests().licensed()
    for (raw,domain,keyword,code) in [("液氮冷冻",CodingType.pr,"皮肤冷冻治疗","10070473"),
                                      ("网织红细胞千分率下降",.ae,"网织红细胞计数降低","10038790")] {
      let run = try QuickCoding(raw,domain:domain,reader:reader)
      _ = try await run.run()
      let ai = client()
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.dgx,
        stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
      StubHTTP.reset(catalog + [ordinary(#"{"1":"\#(keyword)"}"#),.body(200,"application/json",clefAnswer(1,0)),
                                ordinary(#"{"1":["\#(code)",1]}"#)])
      let r = try await run.session.supplementAI(ai,pipeline:pipeline)
      XCTAssertEqual(r.metrics.recalledTop.items,1)
      XCTAssertEqual(r.metrics.recalledChoice.items,0)
      XCTAssertEqual(r.metrics.stage1FastPass,0)
      XCTAssertEqual(r.metrics.secondItems,1)
      XCTAssertEqual(r.matched,0)
      XCTAssertEqual(r.attention,1)
      XCTAssertFalse(r.metrics.stage1Fallback)
    }
  }
}
#endif

extension LLMClientTests {
  func testGenericLesionMustPreserveAnatomicalSite() {
    func passes(_ raw: String, _ llt: String, _ pt: String? = nil, english: [String] = []) -> Bool {
      ClinicalLinguistics.preservesQualifiers(raw,llt:llt,pt:pt ?? llt,english:english,domain:.mh)
    }
    for (raw, generic) in [
      ("左肺上叶下舌段结节","结节"), ("右肺中叶结节","结节"), ("肝右叶结节","结节"), ("左肾囊肿","囊肿"),
      ("甲状旁腺增生","增生"), ("颅内出血","出血"), ("睾丸肿物","肿物"), ("动脉狭窄","狭窄"),
      ("pulmonary nodule","nodule")
    ] {
      XCTAssertFalse(passes(raw,generic),raw)
    }
    for (raw, specific) in [
      ("右肺下叶点状钙化灶","肺钙化"), ("左肺上叶钙化灶","肺钙化"), ("肝脏小囊肿","肝囊肿"),
      ("左肾小囊肿","肾囊肿"), ("双肺弥漫性小气道病变","小气道疾病"), ("双肺门多发淋巴结影","肺门淋巴结病"),
      ("肝右叶低密度灶","肝病损"), ("左肺下叶支气管限局性扩张","支气管扩张"), ("心包少许积液","心包积液"),
      ("结节","结节")
    ] {
      XCTAssertTrue(passes(raw,specific),raw)
    }
    XCTAssertTrue(passes("右肺结节","肺结节","结节"))
    XCTAssertTrue(passes("右肺结节","结节","肺结节"))
    XCTAssertTrue(passes("右肺结节","结节",english:["pulmonary nodule"]))
  }
}

#if INTERNAL_DGX
extension LLMClientTests {
  func testBothAIStagesKeepSiteFreeNoduleAsSuggestionOnly() async throws {
    let reader = try V22Tests().licensed()
    let bare = try QuickCoding("结节",domain:.mh,reader:reader)
    let local = try await bare.run()
    XCTAssertEqual(local.first?.triage,.localConfirmed)
    for raw in ["左肺上叶下舌段结节","右肺中叶结节"] {
      let run = try QuickCoding(raw,domain:.mh,reader:reader)
      _ = try await run.run()
      let ai = LLMClient(enabled:true,preset:.cms,apiKey:"test",protocolClasses:[StubHTTP.self])
      let pipeline = TwoStageCodingOrchestrator(stage2:ai,endpointID:.cms,
        stage1:Clef2Stage1Judge(key:"test",protocolClasses:[StubHTTP.self]),internalOptIn:true)
      StubHTTP.reset([cmsCatalog,ordinary(#"{"1":"结节"}"#),.body(200,"application/json",clefAnswer(1,0)),
                      ordinary(#"{"1":["10054107",1]}"#)])
      let result = try await run.session.supplementAI(ai,pipeline:pipeline)
      XCTAssertFalse(result.metrics.stage1Fallback)
      XCTAssertEqual(result.metrics.recalledTop.items,1)
      XCTAssertEqual(result.metrics.stage1FastPass,0)
      XCTAssertEqual(result.metrics.secondItems,1)
      XCTAssertEqual(result.matched,0)
      XCTAssertEqual(result.attention,1)
      let rows = await run.rows()
      XCTAssertEqual(rows.first?.llt?.code,10054107)
      XCTAssertEqual(rows.first?.triage,.aiSuggestion)
    }
  }
}
#endif

extension LLMClientTests {
  @MainActor func testEmptySandboxLocalImportAuditAndQuickWithoutTraffic() async throws {
    let helper = CodingEngineTests(), dir = helper.root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let reader = try helper.fixture(dir)
    let resolver = CredentialResolver(file: dir.appending(path: "absent/.env"), environment: [:], lookup: { _ in nil })
    let app = AppState(prefsStore: .init(ephemeral: true), cache: dir, credentialResolver: resolver)
    XCTAssertFalse(app.isAIConfigured)
    XCTAssertEqual(app.aiAvailabilityState, .disabled)
    app.openAISettings()
    XCTAssertEqual(app.settingsSection, .ai)
    XCTAssertEqual(app.activeRootSheet, .settings)
    app.activeRootSheet = nil
    app.aiEnabled = true
    XCTAssertEqual(app.aiAvailabilityState, .missingCMSKey)
    XCTAssertFalse(app.aiClient.enabled)
    app.activeReader = reader
    StubHTTP.reset([])
    let offline = client(key: "")
    app.aiClient = offline
    let doc = try ListingParser.parse(data: Data("AETERM,SITEID\n呕吐,A\nxyzxyzxyz,A".utf8), filename: "synthetic.csv")
    app.coding.document = doc
    await app.applyColumnMapping(overrides: doc.suggestedColumns, metaColumns: [])
    XCTAssertEqual(app.coding.rowSummaries.map(\.triage), [.localConfirmed, .aiPending])
    XCTAssertTrue(app.coding.lastAIBatchFailedIDs.isEmpty)
    XCTAssertNil(app.lastAIBatch)
    XCTAssertFalse(app.coding.isSuggesting)
    XCTAssertFalse(app.coding.supplementingAI)
    XCTAssertEqual(app.toast?.severity, .ok)
    let session = try XCTUnwrap(app.coding.session)
    let id = try XCTUnwrap(app.coding.rowSummaries.last?.id)
    let single = try await app.requestAI(termID: id)
    XCTAssertNil(single)
    let batch = try await app.runAIBatchForAttention()
    let direct = try await session.supplementAI(offline)
    for result in [batch, direct] {
      XCTAssertTrue(result.requiresConfiguration)
      XCTAssertEqual(result.failed, 0)
      XCTAssertNil(result.firstError)
      XCTAssertFalse(result.message.contains("失败"))
    }
    let rows = try await app.runQuick("呕吐\nxyzxyzxyz", domain: .ae)
    XCTAssertEqual(rows.map(\.triage), [.localConfirmed, .aiPending])
    let quick = try XCTUnwrap(app.quick)
    let delta = try await quick.session.requestAI(id: rows[1].id, client: offline)
    XCTAssertNil(delta)
    let after = await quick.rows()
    XCTAssertEqual(rows, after)
    let coded = try ListingParser.parse(data: Data("AETERM,AELLTCD\n呕吐,10000100".utf8), filename: "coded.csv")
    try await app.startAudit(document: coded)
    let audit = try XCTUnwrap(app.audit)
    let original = try XCTUnwrap(audit.rows.first)
    let proposed = try await app.requestAuditAI(rowID: original.id)
    let raw = try await audit.proposeAI(rowID: original.id, client: offline)
    XCTAssertNil(proposed)
    XCTAssertNil(raw)
    XCTAssertEqual(audit.rows.first?.submittedLLT, original.submittedLLT)
    XCTAssertFalse(app.auditHasUnsavedEdits)
    XCTAssertTrue(app.auditSuggestions.isEmpty)
    XCTAssertTrue(StubHTTP.bodies.isEmpty)
    app.openAISettings()
    XCTAssertEqual(app.settingsSection, .ai)
    XCTAssertEqual(app.activeTab, .settings)
  }

  @MainActor func testAvailabilityAndCustomGatewayWireEffort() async throws {
    let dir = CodingEngineTests().root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let app = AppState(prefsStore: .init(ephemeral: true), cache: dir)
    app.aiEnabled = true
    app.aiApiKey = "test-api-key-placeholder"
    XCTAssertTrue(app.isAIConfigured)
    app.aiEnabled = false
    XCTAssertFalse(app.isAIConfigured)
    app.aiEnabled = true
    app.endpointID = .custom
    app.aiApiKey = "test-api-key-placeholder"
    XCTAssertEqual(app.aiAvailabilityState, .incompleteGateway)
    app.aiCustomURL = "https://other.invalid/v1"
    app.aiCustomModel = " "
    app.aiApiKey = "test-api-key-placeholder"
    XCTAssertFalse(app.aiClient.enabled)
    app.aiCustomModel = "model-x"
    app.aiApiKey = "  "
    XCTAssertEqual(app.aiAvailabilityState, .missingGatewayKey)
    app.aiApiKey = "test-api-key-placeholder"
    XCTAssertTrue(app.isAIConfigured)
    XCTAssertNil(app.aiUnconfiguredReason)
    #if !INTERNAL_DGX
    let ai = LLMClient(enabled: true, preset: app.currentAIPreset, apiKey: "test", effort: "medium", protocolClasses: [StubHTTP.self])
    StubHTTP.reset([.body(200, "application/json", #"{"data":[{"id":"model-x"}]}"#), stream("OK")])
    guard case .success = try await ai.probeConnection() else { return XCTFail() }
    let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: StubHTTP.bodies[1]) as? [String:Any])
    XCTAssertEqual(body["reasoning_effort"] as? String, "medium")
    #endif
  }

  #if !INTERNAL_DGX
  @MainActor func testPublicSingleLayerDirectRecallSplitAndProgress() async throws {
    let run = try QuickCoding("头痛\n血小板升高\n待确认表述甲\n待确认表述乙", reader: V22Tests().licensed())
    let local = try await run.run()
    XCTAssertEqual(local.map(\.triage), [.localConfirmed, .aiPending, .aiPending, .aiPending])
    StubHTTP.reset([cmsCatalog, ordinary(#"{"1":["10051608",0.98],"2":"头痛","3":{"needs_split":true}}"#),
                    ordinary(#"{"2":["10019211",0.99]}"#)])
    let ai = LLMClient(enabled: true, apiKey: "test", protocolClasses: [StubHTTP.self])
    var progress = [AIBatchProgress]()
    let batch = try await run.session.supplementAI(ai, onBatch: { _, p in progress.append(p) })
    XCTAssertEqual(StubHTTP.lock.withLock { StubHTTP.paths }, ["/v1/models", "/v1/chat/completions", "/v1/chat/completions"])
    for data in StubHTTP.bodies.dropFirst() {
      try checkFlashRequest(data, effort: "low")
      XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(LLMClient.efficientThinking))
    }
    XCTAssertEqual(batch.metrics.firstWrites, 1)
    XCTAssertEqual(batch.metrics.secondWrites, 1)
    XCTAssertEqual(batch.metrics.splitHolds, 1)
    XCTAssertEqual(batch.matched + batch.attention + batch.skipped, 3)
    XCTAssertEqual(batch.failed, 0)
    XCTAssertEqual(progress.last?.completedUnique, 3)
    XCTAssertEqual(progress.last?.totalUnique, 3)
    XCTAssertFalse(batch.message.contains("快速初判"))
    XCTAssertFalse(CodingTriageFilter.allCases.contains { $0.labelZh.contains("快速初判") })
    let rows = await run.rows()
    XCTAssertEqual(rows[0], local[0])
    XCTAssertEqual(rows[1].llt?.code, 10051608)
    XCTAssertEqual(rows[2].llt?.code, 10019211)
    XCTAssertEqual(rows[3].triage, .manualAttention)
    let pending = await run.session.aiEligibleIDs
    XCTAssertTrue(pending.isEmpty)
  }
  #endif
}
