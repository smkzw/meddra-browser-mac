import XCTest
@testable import MedDRACore
@testable import MedDRAApp

final class V25Tests: XCTestCase {
    func root() throws -> URL {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at:dir) }
        return dir
    }

    func testProjectCommitRecoveryBaselineAndLedger() async throws {
        let dir = try root(), reader = try V22Tests().licensed(), identity = DictionaryIdentity(reader:reader)
        let store = ProjectStore(root:dir)
        let project = try await store.saveProject(.init(studyCode:"A",name:"A",dictionary:identity),expectedRevision:0)
        let listing = try CodingEngineTests().listing("AETERM\n头痛\n恶心\n呕吐")
        let session = try CodingSession(listing:listing,reader:reader)
        try await session.suggestBatch()
        let first = try await session.checkpoint()
        let batch = try await store.saveBatch(first,to:project.id,expectedRevision:0)
        let noHistory = try await store.recommendedBaseline(for:project.id,before:Date(),excluding:UUID(),dictionary:identity)
        XCTAssertNil(noHistory)
        XCTAssertTrue(batch.label.hasSuffix("切库 #1"))
        let folder = dir.appending(path:"\(project.id.uuidString)/batches/\(batch.id.uuidString)")
        let fm = FileManager.default
        XCTAssertEqual(try fm.attributesOfItem(atPath:folder.path)[.posixPermissions] as? Int,0o700)
        XCTAssertEqual(try fm.attributesOfItem(atPath:folder.appending(path:batch.draftRef).path)[.posixPermissions] as? Int,0o600)
        try Data("partial".utf8).write(to:folder.appending(path:"draft-2.json"))
        let restored = try await ProjectStore(root:dir).open(batch,reader:reader)
        try await restored.bindOriginal(listing)
        try await restored.applyDecision(termID:listing.terms[0].id,input:.init(state:.accepted,lltCode:10019211))
        try await restored.applyDecision(termID:listing.terms[1].id,input:.init(state:.querySplit,note:"核实"))
        let second = try await restored.checkpoint()
        let saved = try await store.saveBatch(second,to:project.id,expectedRevision:1)
        XCTAssertEqual(saved.stats.confirmed,1)
        XCTAssertEqual(saved.stats.queries,1)
        let ledger = try await store.queries(for:project.id)
        XCTAssertEqual(ledger.first?.originalRowNumber,3)
        XCTAssertEqual(ledger.first?.columnIndex,0)
        XCTAssertEqual(ledger.first?.batchID,batch.id)
        let candidate = try await store.recommendedBaseline(for:project.id,before:Date(),excluding:UUID(),dictionary:identity)
        XCTAssertEqual(candidate?.revision,2)
        let baseline = try await store.baseline(saved,dictionary:identity)
        let next = try CodingSession(listing:listing,reader:reader)
        let diff = try await next.compareBaseline(baseline)
        XCTAssertEqual(diff.unchangedInherited,1)
        XCTAssertEqual(diff.added,2)
        do { _ = try await store.saveBatch(second,to:project.id,expectedRevision:1); XCTFail() }
        catch CodingError.superseded {}
        try Data().write(to:folder.appending(path:saved.reviewRef))
        do { _ = try await store.open(saved,reader:reader); XCTFail() } catch {}
    }

    func testDecisionLayersAndConfirmedPromotion() async throws {
        let dir = try root(), reader = try V22Tests().licensed(), identity = DictionaryIdentity(reader:reader)
        let file = dir.appending(path:"decisions.json")
        let global = DecisionStore(file:file)
        let old = try await global.save(domain:.ae,rawTerm:"头痛",lltCode:10019211,rationale:"个人",reader:reader)
        let bytes = try Data(contentsOf:file)
        let store = ProjectStore(root:dir.appending(path:"projects"))
        let p = try await store.saveProject(.init(studyCode:"A",name:"A",dictionary:identity),expectedRevision:0)
        let project = try await store.decisions(for:p.id,dictionary:identity,global:global)
        let local = try await project.save(domain:.ae,rawTerm:"头痛",lltCode:10028813,rationale:"不同意见",reader:reader)
        let index = try await project.lookup(for:identity)
        XCTAssertEqual(index.matches.values.first,local)
        let run = try QuickCoding("头痛",reader:reader)
        let rows = try await run.run(store:project)
        XCTAssertEqual(rows.first?.llt?.code,local.lltCode)
        XCTAssertEqual(try Data(contentsOf:file),bytes)
        guard case .conflict(let existing,let proposed) = try await project.promoteDecisionToGlobal(local,reader:reader) else { return XCTFail() }
        XCTAssertEqual(old,existing)
        XCTAssertEqual(proposed,local)
        XCTAssertEqual(try Data(contentsOf:file),bytes)
        guard case .saved = try await project.promoteDecisionToGlobal(local,replacing:existing,reader:reader) else { return XCTFail() }
        XCTAssertEqual(try Data(contentsOf:file.appendingPathExtension("pre-v25")),bytes)
        let all = try await global.list()
        XCTAssertEqual(all,[local])
        var incompatible = local
        incompatible.sourceSignature = String(repeating:"0",count:64)
        do { try await project.importJSON(JSONEncoder().encode([incompatible])); XCTFail() } catch {}
        let unchanged = try await project.list()
        XCTAssertEqual(unchanged,[local])
    }

    func testUnifiedReviewExcelOriginalAndSixColumns() async throws {
        let reader = try V22Tests().licensed(), dir = try root()
        let values = [["AETERM","AELLTCD","AEPTCD"],["头痛","10019211","10019211"],
                      ["头痛","10019211","10019211"],["恶心","10028813","10028813"],
                      ["头痛","10019211","10028813"]]
        let body = values.enumerated().map { i, row in
            "<row r=\"\(i+1)\">" + row.enumerated().map { j,value in
                XLSXFixture.inline(["A","B","C"][j]+String(i+1),value)
            }.joined() + "</row>"
        }.joined()
        let files = XLSXFixture.files(sheets:[("AE",XLSXFixture.sheet(body)),("Other",XLSXFixture.sheet(""))])
        let source = try XLSXFixture.zip(files,deflated:true,descriptor:true)
        let listing = try ListingParser.extract(ListingParser.parse(data:source,filename:"input.xlsx"))
        let session = try CodingSession(listing:listing,reader:reader)
        try await session.suggestBatch()
        let mode = await session.mode
        XCTAssertEqual(mode,.review)
        let audit = try await session.makeCodingAudit()
        XCTAssertTrue(audit.session === session)
        let ids = audit.rows.map(\.id)
        XCTAssertEqual(ids.count,4)
        do { try await audit.apply(ids:[ids[0],ids[3]],lltCode:10019211); XCTFail() } catch {}
        let unchanged = await audit.resolutions
        XCTAssertTrue(unchanged.isEmpty)
        try await audit.apply(ids:[ids[0]],lltCode:10019211)
        try await audit.apply(ids:[ids[2]],lltCode:nil,note:"核实")
        let tables = await session.sheetTables()
        let row = try XCTUnwrap(tables.first?.rows.first)
        XCTAssertEqual(row.value(for:"submitted.lltCode"),"10019211")
        XCTAssertEqual(row.value(for:"effective.lltCode"),"10019211")
        XCTAssertNil(tables[0].rows[1].effective)
        XCTAssertFalse(tables[0].rows[3].findings.isEmpty)
        let url = dir.appending(path:"out.xlsx")
        let receipt = try await session.exportClinicalExcel(to:url)
        XCTAssertEqual(receipt.codedRows,1)
        XCTAssertEqual(receipt.blankRows,3)
        let zip = try ListingZIP(Data(contentsOf:url),limits:ImportLimits())
        let xml = String(decoding:try zip.content("xl/worksheets/sheet0.xml"),as:UTF8.self)
        for header in ClinicalWorksheet.titles { XCTAssertTrue(xml.contains("复核后 " + header)) }
        let original = try ListingZIP(source,limits:ImportLimits())
        XCTAssertEqual(try zip.content("xl/worksheets/sheet1.xml"),try original.content("xl/worksheets/sheet1.xml"))
        let result = try ListingParser.parse(url:url).sheets[0]
        XCTAssertEqual(result.summary.columns.count,9)
        for (i,row) in result.rows.enumerated() {
            XCTAssertEqual(row.cells[1],values[i+1][1])
            XCTAssertEqual(row.cells[2],values[i+1][2])
            for j in 3...8 { XCTAssertEqual((row.cells[j] ?? "").isEmpty,i != 0) }
        }
        try await session.undoRowOverride()
        let remaining = await audit.resolutions
        XCTAssertEqual(remaining.count,1)
    }

    @MainActor func testAppArchiveAndReopen() async throws {
        let dir = try root(), reader = try V22Tests().licensed()
        let app = AppState(prefsStore:PreferencesStore(ephemeral:true),cache:dir)
        app.activeReader = reader
        let project = try await app.saveProject(.init(studyCode:"S1",name:"Study",dictionary:.init(reader:reader)))
        let listing = try CodingEngineTests().listing("AETERM\n头痛")
        let session = try CodingSession(listing:listing,reader:reader)
        try app.installCoding(session,count:1)
        XCTAssertNil(app.projectID)
        try await app.archiveTemporaryBatch(to:project)
        XCTAssertEqual(app.projectID,project.id)
        let record = try XCTUnwrap(app.activeBatch)
        try await app.selectProject(nil)
        XCTAssertNil(app.projectID)
        try await app.selectProject(project)
        try await app.openBatch(record)
        XCTAssertEqual(app.coding.session?.batchID,session.batchID)
    }
}

extension V25Tests {
    func testCodeOnlyAndEmptyTemplates() async throws {
        let reader = try V22Tests().licensed(), dir = try root()
        let doc = try ListingParser.parse(data:Data("AELLTCD,AEPTCD\n10019211,10019211\n".utf8),filename:"codes.csv")
        let audit = try AuditEngine(document:doc,reader:reader)
        XCTAssertEqual(audit.rows.count,1)
        let listing = await audit.session.snapshot()
        XCTAssertTrue(listing.items.isEmpty)
        try await audit.apply(ids:[audit.rows[0].id],lltCode:10019211)
        let receipt = try await audit.session.exportClinicalExcel(to:dir.appending(path:"result.xlsx"))
        XCTAssertEqual(receipt.codedRows,1)
        let blank = try CodingEngineTests().listing("AETERM,AELLTCD\n头痛,\n")
        let session = try CodingSession(listing:blank,reader:reader)
        let mode = await session.mode
        XCTAssertEqual(mode,.coding)
        let token = await session.revisionToken
        try await session.switchMode(.review,expected:token)
        try await session.suggestBatch()
        let empty = try await session.exportClinicalExcel(to:dir.appending(path:"empty.xlsx"))
        XCTAssertEqual(empty.codedRows,0)
        XCTAssertEqual(empty.blankRows,1)
    }

    func testManualBindingReviewPersistenceAndReplies() async throws {
        let reader = try V22Tests().licensed(), dir = try root()
        let listing = try CodingEngineTests().listing("AETERM,MHTERM,LLTCODE\n头痛,恶心,10019211\n")
        let key = listing.columnOverrides[0].reference
        let session = try CodingSession(listing:listing,reader:reader,reviewBindings:[key:[2]])
        let rows = await session.reviewRows
        XCTAssertEqual(rows.count,1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.id.column,0)
        try await session.applyReview(ids:[row.id],lltCode:nil,note:"待答复",expected:session.revisionToken)
        let queries = await session.queryLedger
        let first = try XCTUnwrap(queries.first)
        try await session.recordReply(to:first.id,note:"已回复",expected:session.revisionToken)
        let store = ProjectStore(root:dir)
        let study = try await store.saveProject(.init(studyCode:"P",name:"P",dictionary:session.dictionary),expectedRevision:0)
        let record = try await store.saveBatch(session.checkpoint(),to:study.id,expectedRevision:0)
        let restored = try await store.open(record,reader:reader)
        try await restored.bindOriginal(listing)
        let replies = await restored.queryLedger
        XCTAssertEqual(replies.first?.status,.answered)
        try await restored.applyReview(ids:[row.id],lltCode:10019211,expected:restored.revisionToken)
        let after = await restored.queryLedger
        XCTAssertEqual(after.first?.status,.resolved)
        let table = await restored.sheetTables()
        XCTAssertEqual(table[0].rows[0].effective?.llt?.code,10019211)
    }
}

extension V25Tests {
    @MainActor func testUnifiedAppImportSignedExportAndProjectLedger() async throws {
        let reader = try V22Tests().licensed(), dir = try root()
        let app = AppState(prefsStore:PreferencesStore(ephemeral:true),cache:dir)
        app.activeReader = reader
        app.aiClient = LLMClient()
        let project = try await app.saveProject(.init(studyCode:"S",name:"Study",dictionary:.init(reader:reader)))
        try await app.selectProject(project)
        let doc = try ListingParser.parse(data:Data("AETERM,AELLTCD\n头痛,10019211\n恶心,10028813\n".utf8),filename:"test.csv")
        try await app.importWorkbench(doc)
        XCTAssertEqual(app.workbenchMode,.review)
        let session = try XCTUnwrap(app.coding.session)
        let rows = await session.reviewRows
        try await app.applyReview(ids:[rows[0].id],lltCode:10019211,expected:XCTUnwrap(app.coding.revisionToken))
        try await app.applyReview(ids:[rows[1].id],lltCode:nil,note:"核实",expected:XCTUnwrap(app.coding.revisionToken))
        let receipt = try await app.exportClinicalExcel(to:dir.appending(path:"signed.xlsx"))
        XCTAssertEqual(receipt.codedRows,1)
        XCTAssertEqual(app.activeBatch?.exports.count,1)
        let csv = try await app.workbenchCSV(queriesOnly:true)
        XCTAssertTrue(String(decoding:csv,as:UTF8.self).contains("核实"))
        let record = try XCTUnwrap(app.projectQueries.first)
        try await app.locateQuery(record)
        XCTAssertEqual(app.coding.rowScrollRequest?.originalRowNumber,3)
        try await app.importWorkbench(doc)
        XCTAssertEqual(app.activeBatch?.baselineBatchID,session.batchID)
        XCTAssertEqual(app.projectBatches.count,2)
    }
}
