import Darwin
import XCTest

@testable import MedDRACore

final class V24Tests: XCTestCase {
  func testPacketIntegrityAndAdaptiveWidth() throws {
    let good = #"{"id":"a","lltCode":"10000000","confidence":1}"#
    for bad in [
      #"{"id":"a","lltCode":"１２３４５６７８","confidence":0.91}"#,
      #"{"id":"a","lltCode":"10000000","confidence":true}"#,
      #"{"id":"a","keyword":"x","confidence":1.01}"#,
      #"{"id":"a","keyword":"x","confidence":1,"confidence":0.5}"#,
      #"{"id":"a","keyword":"x","confidence":1,"other":"x"}"#, good + "," + good,
    ] {
      XCTAssertTrue(BatchScheduler.answers(Data("{\"items\":[\(bad)]}".utf8)).isEmpty)
    }
    XCTAssertEqual(
      BatchScheduler.answers(Data("{\"items\":[\(good)]}".utf8))["a"]?.lltCode, "10000000")
    var q = BatchScheduler(model: "qwen")
    XCTAssertEqual(q.width, 3)
    XCTAssertEqual(q.size, 15)
    XCTAssertEqual(BatchScheduler(model: "qwen", long: true).size, 10)
    let d = BatchScheduler(model: "deepseek")
    XCTAssertEqual(d.width, 2)
    XCTAssertEqual(d.size, 20)
    for (i, t) in [2.0, 5, 10].enumerated() {
      let wait = try XCTUnwrap(q.delay(retry: i))
      XCTAssertTrue((t...t + 0.41).contains(wait))
      q.success()
      XCTAssertEqual(q.limit, 1)
      q.success()
      XCTAssertEqual(q.limit, 3)
    }
    XCTAssertNil(q.delay(retry: 3))
  }
  func testExceptionsAndPrivateColumns() async throws {
    let h = CodingEngineTests()
    let dir = h.root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let reader = try h.fixture(dir)
    let listing = try h.listing(
      "AETERM,姓名,SITEID,恢复\n恶心,PRIVATE,001,10\n恶心,PRIVATE,002,2\n,PRIVATE,003,\n恶心,PRIVATE,004,3")
    let session = try CodingSession(listing: listing, reader: reader)
    try await session.suggestBatch()
    let id = listing.terms[0].id
    let sheet = try XCTUnwrap(listing.sheetStore?.sheets.first)
    XCTAssertEqual(sheet.rows.count, 4)
    XCTAssertTrue(sheet.rows.allSatisfy { $0.cells[1].isEmpty })
    XCTAssertTrue(sheet.facets(for: "raw.1").values.isEmpty)
    XCTAssertEqual(sheet.rowIndices(sort: .ascending("raw.3")), [1, 3, 0, 2])
    XCTAssertEqual(sheet.rowIndices(sort: .descending("raw.3")), [0, 3, 1, 2])
    let a = ColumnFilterSpec(columnKey: "raw.2", selectedValues: ["001", "003", "004"])
    let b = ColumnFilterSpec(columnKey: "raw.3", selectedValues: [ColumnFilterSpec.blank, "3"])
    XCTAssertEqual(sheet.rowIndices(filters: [a, b]), [2, 3])
    XCTAssertEqual(sheet.facets(for: "raw.3", filters: [a, b]).values.count, 3)
    let counts = await session.triageCounts(unique: false)
    XCTAssertEqual(counts[.localConfirmed], 3)
    let scope = RowOverrideScope.singleRow(sheetName: "Sheet1", originalRowNumber: 3)
    try await session.applyDecision(
      termID: id, input: .init(state: .querySplit, note: "核查"), scope: scope)
    try await session.applyDecision(
      termID: id, input: .init(state: .modified, lltCode: 10_000_101, note: "核对"),
      scope: .allMatchingInSheet(sheetName: "Sheet1", termID: id))
    let rows = await session.effectiveOccurrenceSnapshot()
    XCTAssertEqual(rows.map(\.row.status), [.adjusted, .query, .adjusted])
    let unique = await session.uniqueRows()
    XCTAssertEqual(unique.first?.sourceKind, .conflict)
    let audit = try await session.makeCodingAudit()
    XCTAssertEqual(audit.rows.map(\.submittedLLT), [10_000_101, nil, 10_000_101])
    let csv = try await session.exportCodedCSV()
    XCTAssertEqual(String(decoding: csv, as: UTF8.self).components(separatedBy: "\r\n").count, 4)
    let draft = try await session.encodeDraftPack()
    XCTAssertFalse(String(decoding: draft, as: UTF8.self).contains("PRIVATE"))
    let url = dir.appending(path: "draft.json")
    _ = try await session.saveDraftPack(to: url)
    guard
      case .ready(let pack) = try await DraftPack.decodeDraftPack(
        url: url, currentRelease: reader.dictionaryVersion, currentSignature: reader.sourceSignature
      )
    else { return XCTFail() }
    XCTAssertEqual(pack.schemaVersion, 2)
    let restored = try CodingSession(draft: pack, reader: reader)
    try await restored.bindOriginal(listing)
    let path = dir.appending(path: "clean.xlsx")
    let receipt = try await restored.exportClinicalExcel(to: path)
    XCTAssertTrue(receipt.generatedFromText)
    XCTAssertEqual(receipt.codedRows, 2)
    XCTAssertEqual(receipt.blankRows, 2)
    let clean = try ListingParser.parse(url: path)
    XCTAssertEqual(clean.sheets[0].rows[0].cells[2], "001")
    XCTAssertEqual(clean.sheets[0].rows[0].cells[4], "10000101")
    XCTAssertEqual(clean.sheets[0].rows[1].cells[4], "")
    await h.mustThrow { _ = try await restored.exportClinicalExcel(to: path) }
    try await session.applyDecision(
      termID: id, input: .init(state: .rejected),
      scope: .allMatchingInSheet(sheetName: "Sheet1", termID: id, overwriteExistingExceptions: true)
    )
    try await session.undoRowOverride()
    let undone = await session.effectiveOccurrenceSnapshot()
    XCTAssertEqual(undone.map(\.row.status), rows.map(\.row.status))
  }

  func testSurgicalWorkbook() async throws {
    let h = CodingEngineTests()
    let dir = h.root()
    defer { try? FileManager.default.removeItem(at: dir) }
    let reader = try h.fixture(dir)
    for dual in [false, true] {
      let label = dual ? "不良事件名称" : "AETERM"
      let head =
        "<row r=\"1\">" + XLSXFixture.inline("A1", label) + "<c r=\"B1\" s=\"3\"><v>1</v></c></row>"
      let second = dual ? "<row r=\"2\">" + XLSXFixture.inline("A2", "AETERM") + "</row>" : ""
      let body =
        "<row r=\"3\">" + XLSXFixture.inline("A3", "恶心")
        + "<c r=\"B3\" s=\"7\"><f>1+1</f><v>2</v></c></row><row r=\"4\"/>"
      let merge = dual ? "<mergeCells count=\"1\"><mergeCell ref=\"B1:B2\"/></mergeCells>" : ""
      let sheet = XLSXFixture.sheet(head + second + body).replacingOccurrences(
        of: "</worksheet>", with: merge + "</worksheet>")
      let files = XLSXFixture.files(sheets: [("AE", sheet), ("Other", XLSXFixture.sheet(""))])
      let data = try XLSXFixture.zip(files, deflated: true, descriptor: true, zip64: dual)
      let doc = try ListingParser.parse(data: data, filename: "original.xlsx")
      let listing = try ListingParser.extract(doc)
      let run = try CodingSession(listing: listing, reader: reader)
      try await run.suggestBatch()
      let url = dir.appending(path: "\(dual).xlsx")
      let receipt = try await run.exportClinicalExcel(to: url)
      XCTAssertEqual(receipt.codedRows, 1)
      let zip = try ListingZIP(Data(contentsOf: url), limits: ImportLimits())
      let xml = String(decoding: try zip.content("xl/worksheets/sheet0.xml"), as: UTF8.self)
      XCTAssertTrue(xml.contains("<f>1+1</f><v>2</v>"))
      XCTAssertTrue(xml.contains("C1\" s=\"3\""))
      XCTAssertTrue(xml.contains("H3\" s=\"7\""))
      XCTAssertEqual(xml.contains("C1:C2"), dual)
      XCTAssertFalse(xml.contains("置信度"))
      XCTAssertFalse(xml.contains("AI"))
      let result = try ListingParser.parse(url: url)
      XCTAssertEqual(result.sheets[0].summary.columns.count, 8)
      XCTAssertEqual(result.sheets[0].rows.first?.cells[2], "10000100")
    }
  }

  func testTenThousandRows() {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let before = usage.ru_maxrss
    let start = CFAbsoluteTimeGetCurrent()
    let cols = (0..<60).map {
      SheetColumnSpec(index: $0, title: "列", tooltip: "", oid: nil, isSensitive: false)
    }
    let rows = (0..<10000).map { i in
      SheetRowHandle(
        originalRowNumber: i + 2,
        cells: (0..<60).map { j in
          j == 59 ? "记录\(10000-i)" : "临床\((i+j)%101)"
        }, termIDs: [:])
    }
    let table = SheetTableModel(
      name: "fixture", order: 0, columns: cols, headerRows: [1], rows: rows)
    getrusage(RUSAGE_SELF, &usage)
    print(
      "V24_INDEX seconds=\(CFAbsoluteTimeGetCurrent()-start) peakDelta=\(usage.ru_maxrss-before)")
    let values = Set((0..<98).map { "临床\($0)" })
    let filters = (0..<4).map {
      ColumnFilterSpec(columnKey: "raw.\($0)", selectedValues: values, containsText: "临床")
    }
    Self.measure(table, filters: filters, key: "raw.59")
  }
  static func measure(_ table: SheetTableModel, filters: [ColumnFilterSpec], key: String) {
    var times = [Double]()
    for _ in 0..<101 {
      let t = CFAbsoluteTimeGetCurrent()
      let rows = table.rowIndices(filters: filters, sort: .ascending(key))
      let menu = table.facets(for: key, filters: filters)
      times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
      XCTAssertFalse(rows.isEmpty)
      XCTAssertFalse(menu.values.isEmpty)
    }
    let sorted = times.sorted()
    print(
      "V24_PERF rows=\(table.rows.count) cols=\(table.columns.count) first=\(times[0]) p50=\(sorted[50]) p95=\(sorted[95]) max=\(sorted[100])"
    )
    #if !DEBUG
      XCTAssertLessThan(sorted[100], 15)
    #endif
  }
}

extension V24Tests {
  func testDatesAndSameTermAcrossSheets() async throws {
    let h = CodingEngineTests(), dir = h.root()
    defer { try? FileManager.default.removeItem(at:dir) }
    let reader = try h.fixture(dir)
    let sheet = XLSXFixture.sheet(
      "<row r=\"1\">"+XLSXFixture.inline("A1","AETERM")+XLSXFixture.inline("B1","DATE")+"</row>"
      + "<row r=\"2\">"+XLSXFixture.inline("A2","恶心")+XLSXFixture.inline("B2","2026-01-01T23:00:00Z")+"</row>"
      + "<row r=\"3\">"+XLSXFixture.inline("A3","恶心")+XLSXFixture.inline("B3","2026-01-02T00:00:00+08:00")+"</row>")
    let source = dir.appending(path:"original.xlsx")
    try XLSXFixture.zip(XLSXFixture.files(sheets:[("AE",sheet),("AE2",sheet)])).write(to:source)
    let listing = try ListingParser.extract(ListingParser.parse(url:source))
    let session = try CodingSession(listing:listing,reader:reader)
    try await session.suggestBatch()
    let id = try XCTUnwrap(listing.terms.first?.id)
    try await session.applyDecision(termID:id,input:.init(state:.querySplit),scope:.allMatchingInSheet(sheetName:"AE",termID:id))
    let tables = await session.sheetTables()
    XCTAssertEqual(tables[0].rowIndices(sort:.ascending("raw.1")),[1,0])
    XCTAssertEqual(tables[0].rows.map { $0.coding?.status },[.query,.query])
    XCTAssertEqual(tables[1].rows.map { $0.coding?.status },[.matched,.matched])
    try Data().write(to:source)
    let url = dir.appending(path:"changed.xlsx")
    await h.mustThrow { _ = try await session.exportClinicalExcel(to:url) }
    XCTAssertFalse(FileManager.default.fileExists(atPath:url.path))
  }
}
