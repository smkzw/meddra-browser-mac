import XCTest
@testable import MedDRACore

final class IncrementalDiffTests: XCTestCase {
    private let helper = CodingEngineTests()
    private var dir: URL!
    private var reader: Mdx2Reader!

    override func setUpWithError() throws {
        dir = helper.root()
        reader = try helper.fixture(dir)
    }

    override func tearDownWithError() throws {
        reader = nil
        try FileManager.default.removeItem(at: dir)
    }

    private func baseline(_ text: String, filename: String = "baseline.csv") throws -> CodingBaseline {
        let url = dir.appendingPathComponent(filename)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return try CodingBaseline.load(from: url)
    }

    private func compare(_ listing: String, _ previous: String) async throws -> CodingSession {
        let session = try CodingSession(listing: helper.listing(listing), reader: reader)
        try await session.compareBaseline(baseline(previous))
        return session
    }

    func testPartialNewOccurrencesConflictingCodesAndReorderedDates() async throws {
        let current = "AETERM,SUBJID,START_DATE\nNausea,B,02\nNausea,A,01\nVomiting,C,02\nVomiting,D,03\nOedema,E,07\nUrticaria,E,05"
        let prior = """
        raw_term,USUBJID,AESTDAT,LLT_CODE
        Nausea,A,01,10000100
        Vomiting,C,02,10000100
        Vomiting,D,03,10000101
        Urticaria,E,05,10000104
        Oedema,E,06,10000106
        """
        let session = try await compare(current, prior)
        let rows = await session.itemsPage().items
        XCTAssertEqual(rows.map { $0.diff?.category }, [.added,.modifiedVerbatim,.modifiedVerbatim,.unchangedInherited])
        XCTAssertEqual(rows[0].diff?.matchMode, .recordMatched)
        XCTAssertEqual(rows[0].diff?.priorLLTCode, 10000100)
        XCTAssertEqual(rows[0].diff?.inheritedOccurrenceCount, 1)
        XCTAssertEqual(rows[0].diff?.addedOccurrenceCount, 1)
        XCTAssertEqual(rows[1].diff?.changedFields, ["LLT_CODE"])
        XCTAssertEqual(rows[2].diff?.changedFields, ["START_DATE"])
        let n = try await session.applyInheritedDecisions()
        XCTAssertEqual(n, 1)
        let summary = await session.diffSummary
        XCTAssertEqual(summary?.skippedFraction, 0.25)
        for filter in DiffFilter.allCases {
            let page = await session.itemsPage(filter: .init(diff: filter), limit: 1)
            XCTAssertEqual(page.total, rows.filter { filter.matches($0.diff, decision: $0.decision) }.count - (filter == .changesOnly ? 1 : 0))
        }
        await helper.mustThrow { try await session.applyInheritedDecisions(termIDs: [rows.last!.id]) }
        try await session.applyDecision(termID: rows.last!.id, input: .init(state: .rejected))
        let changed = await session.itemsPage(filter: .init(diff: .changesOnly))
        XCTAssertEqual(changed.total, 4)
        XCTAssertFalse(changed.items.last!.decision.inheritedFromBaseline)
    }

    func testTermFallbackCompoundAndDraftRoundTrip() async throws {
        let listing = "AETERM,SUBJID\nNausea,S1\n恶心呕吐,S2\nOld,S3"
        let prior = "TERM_TYPE,VERBATIM,LLT_CODE,DECISION,NOTE\nAE, nausea ,10000100,accepted,\nAE,恶心呕吐,10000100,modified, \nAE,Old,10000100,accepted,"
        let session = try await compare(listing, prior)
        let rows = await session.itemsPage().items
        XCTAssertTrue(rows.allSatisfy { $0.diff?.matchMode == .termMatched })
        XCTAssertEqual(rows.map { $0.diff?.category }, [.unchangedInherited,.modifiedVerbatim,.modifiedVerbatim])
        await helper.mustThrow { try await session.applyInheritedDecisions(termIDs: [rows[1].id]) }
        let updated = try baseline("TERM_TYPE,VERBATIM,LLT_CODE,DECISION,NOTE\nAE,恶心呕吐,10000100,modified,呕吐另记")
        try await session.compareBaseline(updated)
        let count = try await session.applyInheritedDecisions()
        XCTAssertEqual(count, 1)
        let data = try await session.encodeDraftPack()
        guard case .ready(let draft) = try DraftPack.decodeDraftPack(data, currentRelease: reader.dictionaryVersion,
                                                                      currentSignature: reader.sourceSignature) else { return XCTFail() }
        let restored = try CodingSession(draft: draft, reader: reader)
        let item = await restored.snapshot().items[1]
        XCTAssertEqual(item.decision.note, "沿用上轮签核｜呕吐另记")
        XCTAssertEqual(item.decision.state, .modified)
        XCTAssertTrue(item.decision.inheritedFromBaseline)
        XCTAssertNil(item.diff)
    }

    func testDictionaryFailuresAndAmbiguousAnchorAreNeverInherited() async throws {
        let current = "AETERM,SUBJID,AESPID\nA,X,1\nB,X,2\nC,X,3\nD,X,4\nE,X,5"
        let prior = """
        VERBATIM,SUBJID,AESPID,LLT_CODE,PT_CODE,DICTIONARY_VERSION
        A,X,1,99999999,10000100,29.0
        B,X,2,10000999,10000100,29.0
        C,X,3,10000100,10000101,29.0
        D,X,4,10000100,,29.0
        E,X,5,10000100,10000100,29.0
        F,X,5,10000100,10000100,29.0
        """
        let session = try await compare(current, prior)
        let rows = await session.itemsPage().items
        XCTAssertEqual(rows.compactMap { $0.diff?.conflictReason }, [.missingLLT,.nonCurrentLLT,.parentPTChanged])
        XCTAssertEqual(rows[3].diff?.changedFields, ["PT_CODE"])
        XCTAssertTrue(rows[4].diff?.changedFields.contains("RECORD_ANCHOR") == true)
        for row in rows { await helper.mustThrow { try await session.applyInheritedDecisions(termIDs: [row.id]) } }
        let count = try await session.applyInheritedDecisions()
        let revision = await session.editRevision
        XCTAssertEqual(count, 0)
        XCTAssertEqual(revision, 0)
    }

    func testMalformedUnsignedAndSensitiveColumns() async throws {
        for invalid in ["", "SUBJID,LLT_CODE\nS,10000100", "raw_term,LLT_CODE\nfoo,abc", "VERBATIM,LLT_CODE\n\"foo,10000100",
                        "VERBATIM,LLT_CODE,DECISION\nfoo,10000100,pending\nbar,,queried\nbaz,,rejected",
                        "VERBATIM,LLT_CODE,LLT代码\nfoo,10000100,10000101", "VERBATIM,LLT_CODE\nfoo,10000100,extra"] {
            XCTAssertThrowsError(try baseline(invalid)) { error in XCTAssertTrue(error.localizedDescription.contains("基线") || error.localizedDescription.contains("引号")) }
        }
        XCTAssertThrowsError(try baseline("{", filename: "bad.meddra-draft.json"))
        let sensitive = ["姓名","生日","出生年月","SUBJINIT","身份证","电话","邮箱","地址","DOB","PATNAME"]
        let prior = "VERBATIM,LLT_CODE," + sensitive.joined(separator: ",") + "\nNausea,10000100" + String(repeating: ",PRIVATE", count: sensitive.count)
        let baseline = try baseline(prior)
        XCTAssertFalse(String(reflecting: baseline).contains("PRIVATE"))
        let session = try CodingSession(listing: helper.listing("AETERM\nNausea"), reader: reader)
        try await session.compareBaseline(baseline)
        try await session.applyInheritedDecisions()
        let data = try await session.encodeDraftPack()
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE"))
    }

    func testLegacyCSVAndChangesInClinicalFields() async throws {
        let legacy = """
        词典版本,索引签名,审阅状态,原词,编码类型,源文件,来源Sheet,来源列,原始行号,LLT代码,PT代码,Sheet1 · 受试者编号 (SUBJID) [2],Sheet1 · 是否SAE [3],备注
        29.1,x,人工接受,Nausea,AE,a.csv,Sheet1,1,2,10000100,10000100,S,N,
        """
        let session = try await compare("AETERM,Subject,AESERYN,AEENDTC,AEREL\nNausea,S,Y,01,可能相关", legacy)
        let rows = await session.itemsPage().items
        XCTAssertEqual(rows.first?.diff?.matchMode, .recordMatched)
        XCTAssertEqual(rows.first?.diff?.changedFields, ["END_DATE","RELATIONSHIP","SERIOUS"])
    }

    func testInterchangeAliasesAndSourceDomains() async throws {
        let text = """
        受试者代码,病史名称,事件编号,起始日期,停止日期,是否为严重不良事件,毒性分级,与研究药物的关系,AEDECOD,AESOC
        S,Nausea,1,01,02,N,1,无关,不使用,不使用
        """
        let listing = try helper.listing(text)
        XCTAssertEqual(listing.terms.map(\.codingType), [.mh])
        XCTAssertEqual(listing.terms[0].occurrences[0].clinicalFields,
                       ["SUBJID":"S","AESPID":"1","START_DATE":"01","END_DATE":"02","SERIOUS":"N","SEVERITY":"1","RELATIONSHIP":"无关"])
        let events = try helper.listing("SHTERM,PRTRT,AETERM,MHTERM,ALRTERM\nA,B,C,D,E")
        let session = try CodingSession(listing: events, reader: reader)
        for term in events.terms { try await session.applyDecision(termID: term.id, input: .init(state: .accepted, lltCode: 10000100)) }
        let data = try await session.exportCodedCSV()
        var domains = [String]()
        var idx = 0
        try ListingParser.readDelimited(data, delimiter: ",", limits: .init()) { row in
            if row.number == 1 { idx = try XCTUnwrap(row.cells.first { $0.value == "TERM_TYPE" }?.key) }
            else { domains.append(try XCTUnwrap(row.cells[idx])) }
        }
        XCTAssertEqual(domains, ["SH","PR","AE","MH","ALR"])
        let draft = try await session.encodeDraftPack()
        guard case .ready(let pack) = try DraftPack.decodeDraftPack(draft, currentRelease: reader.dictionaryVersion, currentSignature: reader.sourceSignature) else { return XCTFail() }
        XCTAssertEqual(pack.terms, events.terms)
        let summary = try await session.compareBaseline(baseline(String(decoding: data, as: UTF8.self)))
        XCTAssertEqual(summary.unchangedInherited, 5)
    }
}

extension IncrementalDiffTests {
    func testRepeatedOccurrencesPlaceholdersAndRecomparison() async throws {
        let session = try await compare("SUBJID,AETERM\nS1,Nausea\nS1,Nausea\nUNK,Vomiting\nS3,N/A\nS4,Oedema",
            "SUBJID,VERBATIM,LLT_CODE\nS1,Nausea,10000100\nUNK,Vomiting,10000101\nS3,N/A,10000102\nS4,Oedema,10000106")
        let page = await session.itemsPage()
        XCTAssertEqual(page.items.map { $0.diff?.category }, [.added,.added,.modifiedVerbatim,.unchangedInherited])
        XCTAssertEqual(page.items[0].diff?.addedOccurrenceCount, 1)
        let count = try await session.applyInheritedDecisions()
        XCTAssertEqual(count, 1)
        let next = try await session.compareBaseline(baseline("SUBJID,VERBATIM,LLT_CODE\nS4,Oedema,10000100"))
        XCTAssertEqual(next.inherited, 0)
        let visible = await session.itemsPage(filter: .init(diff: .changesOnly))
        XCTAssertEqual(visible.total, 4)
        XCTAssertEqual(visible.items.last?.decision.lltCode, 10000106)
    }

    func testPriorityAndFullWidthCompound() throws {
        let events = try helper.listing("AETERM,筛选号,USUBJID,SUBJID,旧编号(SUBJID),Subject Initial\nA,1,2,3,4,PRIVATE\nB,1,2,,4,PRIVATE")
        XCTAssertEqual(events.terms.map { $0.occurrences[0].clinicalFields["SUBJID"] }, ["3","2"])
        XCTAssertFalse(String(reflecting: events).contains("PRIVATE"))
        let paired = try helper.listing("MHTERM,参与者编号,MH1STDAT,MH1ENDAT,是否为SAE？(SAEYN),CTCAE等级(GRADE),AESEV2,SAEYN2\nA,S,01,02,N,1,2,Y")
        XCTAssertEqual(paired.terms[0].occurrences[0].clinicalFields, ["SUBJID":"S", "START_DATE":"01", "END_DATE":"02", "SERIOUS":"N", "SEVERITY":"1"])
        XCTAssertEqual(ClinicalLinguistics.compoundSegments("ALT／AST升高"), ["ALT升高","AST升高"])
    }
}
