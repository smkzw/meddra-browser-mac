import XCTest

@testable import MedDRAApp
@testable import MedDRACore

final class V23Tests: XCTestCase {
  func testResolver() throws {
    let dir = CodingEngineTests().root()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "test.env")
    #if INTERNAL_DGX
    try Data("\u{feff}  export DGX_HOME_API_KEY = 'example=#' # ignored\r\n".utf8).write(to: url)
    #else
    try Data("export CMS_SMK_API_KEY = 'example=#' # ignored\n".utf8).write(to: url)
    #endif
    let resolver = CredentialResolver(file: url, environment: [:], lookup: { _ in nil })
    for mode in [0o600, 0o400, 0o644] {
      try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
      #if INTERNAL_DGX
      XCTAssertEqual(resolver.resolve(.dgx).source, mode == 0o644 ? .permissionError : .envFile)
      #else
      XCTAssertEqual(resolver.resolve(.cms).source, mode == 0o644 ? .permissionError : .envFile)
      #endif
    }
    let other = CredentialResolver(
      file: url, environment: ["CMS_SMK_API_KEY":"synthetic"], lookup: { $0 == "cms" ? "override" : nil })
    XCTAssertEqual(other.resolve(.cms).source, .keychainOverride)
    XCTAssertEqual(other.resolve(.custom).source, .missing)
    XCTAssertEqual(other.resolve(.custom, custom: "https://other.invalid").source, .missing)
    XCTAssertEqual(
      EndpointID.custom.account(custom: "https://OTHER.invalid:443/v1/"),
      "custom:https://other.invalid/v1")
    for url in ["http://a.invalid", "https://user@a.invalid", "https://a.invalid?anything"] {
      XCTAssertNil(EndpointID.custom.url(custom: url))
    }
  }

  func testHeadersAndClipboard() throws {
    let doc = try ListingParser.parse(
      data: Data("受试者编号 (SUBJID),项目 (ALRTERM),结果 (ALRRES)\nXXX,项目,0".utf8), filename: "sample.csv")
    let columns = try XCTUnwrap(doc.summaries.first).columns
    XCTAssertEqual(columns.first?.displayName, "受试者编号 (SUBJID)")
    XCTAssertTrue(columns[1].suspectedLabResults)
    XCTAssertNotNil(columns[1].suggestedCodingType)
    let reader = try V22Tests().licensed()
    let term = try XCTUnwrap(reader.term(code: 10_033_511, level: .llt))
    let path = try XCTUnwrap(reader.paths(for: term).first(where: \.isPrimary))
    let text = formatTermSummary(term: term, path: path)
    XCTAssertTrue(text.hasPrefix("PT 关节痛 (10003239) · LLT 关节疼痛 (10033511) · SOC "))
    let copied = formatVerbatimAndCoding(
      verbatim: "头痛，受试者编号:ABC123，/Users/example/abc", llt: nil, pt: nil, soc: nil)
    XCTAssertFalse(copied.contains("ABC123"))
    XCTAssertFalse(copied.contains("example"))
    XCTAssertEqual(sanitizedVerbatim("ALT/AST升高"), "ALT/AST升高")
    XCTAssertEqual(
      SearchEngine(reader: reader).search("多处关节疼痛").hits.first?.explanationZh, "部分词义匹配")
  }

  @MainActor func testTaskShelfAndExports() async throws {
    let dir = CodingEngineTests().root()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let reader = try V22Tests().licensed()
    let app = AppState(prefsStore: .init(ephemeral: true), cache: dir)
    app.activeReader = reader
    let run = try QuickCoding("头痛\n恶心", reader: reader)
    let rows = try await run.run()
    try app.installCoding(run.session, count: 2)
    await app.coding.refreshFromSession(reader: reader)
    let id = rows[0].id
    app.coding.selectedTermID = id
    try await app.acceptDisplayed(id: id, expectedLLT: 10_019_211)
    _ = try await run.session.exportCodedCSV()
    XCTAssertTrue(app.hasUnsavedEdits)
    let original = try XCTUnwrap(app.recentSessionFiles.first)
    app.closeCurrentCodingSession()
    XCTAssertNil(app.coding.session)
    XCTAssertTrue(app.coding.hasUnsavedHumanEdits)
    for _ in 0..<6 {
      let other = try QuickCoding("头痛", reader: reader)
      try app.installCoding(other.session, count: 1)
    }
    XCTAssertEqual(app.recentSessionFiles.count, 5)
    try await app.restoreRecentSession(id: original.id)
    XCTAssertTrue(app.coding.session === run.session)
    XCTAssertEqual(app.coding.selectedTermID, id)
    let receipt = try await app.exportAndContinue(kind: .coding, to: dir.appending(path: "all"))
    XCTAssertEqual(receipt.formalCount + receipt.exceptionCount, 2)
    XCTAssertFalse(app.hasUnsavedEdits)
    let doc = try ListingParser.parse(
      data: Data("AETERM,AELLTCD\n头痛,10019211\n恶心,10028813".utf8), filename: "private.csv")
    try await app.startAudit(document: doc)
    let audit = try XCTUnwrap(app.audit)
    let first = audit.rows[0].id
    let second = audit.rows[1].id
    try await audit.apply(ids: [first, second], lltCode: 10_019_211)
    let actions = await audit.resolutions
    XCTAssertEqual(actions[first]?.kind, .confirmed)
    XCTAssertEqual(actions[second]?.kind, .changed)
    let csv = try await audit.csv(ids: [first])
    XCTAssertTrue(String(decoding: csv, as: UTF8.self).contains("已确认原码"))
    await audit.undoResolution(id: second)
    await audit.clearResolution(id: first)
    await audit.undo()
    let restored = await audit.resolutions
    XCTAssertEqual(restored.count, 1)
    XCTAssertEqual(restored[first]?.kind, .confirmed)
    try await audit.apply(ids: [second], lltCode: nil)
    try await audit.export(to: dir.appending(path: "part"), ids: [first])
    XCTAssertTrue(app.auditHasUnsavedEdits)
    let record = try XCTUnwrap(app.recentSessionFiles.first)
    XCTAssertFalse(record.filename.contains("private"))
    app.closeCurrentAuditSession()
    XCTAssertTrue(app.hasUnsavedEdits)
    try await app.restoreRecentSession(id: record.id)
    XCTAssertTrue(app.audit === audit)
    let report = try await app.exportAndContinue(kind: .audit, to: dir.appending(path: "audit"))
    XCTAssertEqual(report.queryCount, 1)
    XCTAssertFalse(app.hasUnsavedEdits)
  }
}
