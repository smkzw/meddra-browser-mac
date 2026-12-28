import XCTest
@testable import MedDRACore
@testable import MedDRAApp

@MainActor final class V25BlindFixTests: XCTestCase {
    private func workspace() throws -> (AppState,Mdx2Reader,URL) {
        let reader = try V22Tests().licensed(), dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at:dir) }
        let app = AppState(prefsStore:.init(ephemeral:true),cache:dir)
        app.activeReader = reader
        app.aiClient = LLMClient()
        app.activeTab = .coding
        return (app,reader,dir)
    }

    private func document(_ text:String) throws -> ListingDocument {
        try ListingParser.parse(data:Data(text.utf8),filename:"fixture.csv")
    }

    func testReviewFiltersBlockHiddenShortcutsAndCSV() async throws {
        let (app,_,dir) = try workspace()
        try await app.importWorkbench(document("AETERM,AELLTCD,AEPTCD\n头痛,10019211,10019211\n恶心,10028813,10019211"))
        let c = app.coding, session = try XCTUnwrap(c.session)
        let table = try XCTUnwrap(c.selectedTable)
        let id = try XCTUnwrap(table.rows[0].coding?.id)
        XCTAssertEqual(table.rows[0].reviewStatus,.consistent)
        XCTAssertEqual(table.rows[1].submitted?.risk,.p0)
        let token = try XCTUnwrap(c.revisionToken)
        c.selectedOriginalRowBySheet[table.sheetName] = 2
        c.selectedOriginalRowsBySheet[table.sheetName] = [2,3]
        c.selectedTermID = id
        XCTAssertNotNil(c.focusedKey(for:id))
        app.handleCodingShortcut("a")
        c.reviewFilter = .needsReview
        XCTAssertNil(c.focusedKey(for:id))
        XCTAssertNil(c.selectedTermID)
        XCTAssertEqual(c.visibleIndices(),[1])
        for key in ["a","e","r","u"] { app.handleCodingShortcut(key) }
        await Task.yield()
        let after = await session.revisionToken
        XCTAssertEqual(after,token)
        XCTAssertNil(c.recodeTarget)
        // A stale domain criterion must not re-admit hidden positions or drop the visible row.
        c.codingTypeFilter = .sh
        let plan = c.exportPlan(.filtered)
        c.codingTypeFilter = nil
        XCTAssertEqual(plan.rows.map { $0.occurrence.row },[3])
        let bundle = try await session.exportBundle(to:dir.appending(path:"bundle"),scope:plan.scope)
        XCTAssertEqual(bundle.formalCount,0)
        XCTAssertEqual(bundle.exceptionCount,1)
        let receipt = try await session.exportClinicalExcel(to:dir.appending(path:"check.xlsx"))
        XCTAssertEqual(receipt.codedRows,0)
        c.reviewSeveritySubFilter = .major
        XCTAssertTrue(c.visibleIndices().isEmpty)
        c.reviewSeveritySubFilter = .critical
        XCTAssertEqual(c.visibleIndices(),[1])
        c.consistencyFilterGroup = ("分组",[try XCTUnwrap(table.rows[0].submitted?.id.key)])
        XCTAssertTrue(c.exportPlan(.filtered).rows.isEmpty)
        c.reviewFilter = .all
        XCTAssertEqual(c.visibleIndices(),[0])
        c.consistencyFilterGroup = nil
        try await app.applyReview(ids:[XCTUnwrap(table.rows[0].submitted?.id)],lltCode:10019211,expected:token)
        c.reviewFilter = .consistent
        XCTAssertTrue(c.visibleIndices().isEmpty)
        c.reviewFilter = .resolved
        XCTAssertEqual(c.visibleIndices(),[0])
    }

    func testTemplateAndAmbiguousBindings() async throws {
        let (app,reader,_) = try workspace()
        for domain in ["AE","MH","PR","SH","MH1"] {
            for level in ["LLT","PT","SOC"] {
                for suffix in ["CD","NAME"] {
                    let field = try XCTUnwrap(AuditField.parse("\(domain)TERM_\(level)_\(suffix)"))
                    XCTAssertEqual(field.prefix,domain)
                    XCTAssertEqual(field.code,suffix == "CD")
                }
            }
        }
        let doc = try document("AETERM,AETERM_LLT_CD\n头痛, \n")
        XCTAssertEqual(doc.defaultWorkbenchMode,.coding)
        try await app.importWorkbench(doc,mode:doc.defaultWorkbenchMode)
        XCTAssertEqual(app.workbenchMode,.coding)
        let ambiguous = try document("AETERM,MHTERM,LLTCODE\n头痛,恶心,10019211\n")
        XCTAssertEqual(ambiguous.defaultWorkbenchMode,.review)
        let targets = ambiguous.defaultCodingSelection()
        XCTAssertEqual(ambiguous.unpairedCodingColumns(for:targets).map(\.columnIndex),[2])
        XCTAssertTrue(ambiguous.unpairedCodingColumns(for:targets,bindings:[targets[0].reference:[2]]).isEmpty)
        XCTAssertThrowsError(try CodingSession(listing:ListingParser.extract(ambiguous),reader:reader))
        let xml = (1...40).map { n in
            let raw = XLSXFixture.inline("A\(n)",n == 1 ? "AETERM" : "头痛")
            let code = n == 1 || n == 40 ? XLSXFixture.inline("B\(n)",n == 1 ? "AETERM_LLT_CD" : "10019211") : ""
            return "<row r=\"\(n)\">\(raw)\(code)</row>"
        }.joined()
        let book = try XLSXFixture.zip(XLSXFixture.files(sheets:[("AE",XLSXFixture.sheet(xml))]))
        let late = try ListingParser.parse(data:book,filename:"late.xlsx")
        XCTAssertEqual(late.defaultWorkbenchMode,.review)
    }

    func testUnlinkedQueryProtectionAndPhysicalBlanks() async throws {
        let (app,_,dir) = try workspace()
        try await app.importWorkbench(document("AELLTCD,AEPTCD\n10019211,10019211\n10019211,10019211"))
        let session = try XCTUnwrap(app.coding.session)
        let ids = await session.reviewRows.map(\.id)
        XCTAssertEqual(ids.count,2)
        try await app.applyReview(ids:[ids[0]],lltCode:nil,note:"核对",expected:XCTUnwrap(app.coding.revisionToken))
        let token = try XCTUnwrap(app.coding.revisionToken)
        do { try await app.applyReview(ids:Set(ids),lltCode:10019211,expected:token); XCTFail() } catch {}
        let stats = try await session.checkpoint().stats
        XCTAssertEqual(stats.queries,1)
        XCTAssertEqual(stats.pending,1)
        let table = try XCTUnwrap(app.coding.selectedTable)
        XCTAssertEqual(table.rows[0].reviewStatus,.query)
        XCTAssertTrue(table.rows[0].isException)
        XCTAssertNil(table.rows[0].effective)
        try await app.applyReview(ids:[ids[1]],lltCode:10019211,expected:token)
        XCTAssertEqual(app.coding.selectedTable?.rows.compactMap(\.effective).count,1)
        let signed = try await session.checkpoint().stats
        XCTAssertEqual(signed.confirmed,1)
        let url = dir.appending(path:"out.xlsx")
        let receipt = try await session.exportClinicalExcel(to:url)
        XCTAssertEqual(receipt.codedRows,1)
        let xml = String(decoding:try ListingZIP(Data(contentsOf:url),limits:ImportLimits()).content("xl/worksheets/sheet1.xml"),as:UTF8.self)
        XCTAssertTrue(xml.contains("<c r=\"C2\" s=\"0\"/>"))
        let check = Process()
        check.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        check.arguments = ["python3","-B","-c","""
        import sys, openpyxl
        s=openpyxl.load_workbook(sys.argv[1],data_only=True).active
        assert s.max_column == 8
        assert all(s.cell(2,i).value is None for i in range(3,9))
        assert all(s.cell(3,i).value is not None for i in range(3,9))
        """,url.path]
        try check.run()
        check.waitUntilExit()
        XCTAssertEqual(check.terminationStatus,0)
    }

    func testQuickLinesAndCopy() async throws {
        let (_,reader,_) = try workspace()
        XCTAssertThrowsError(try QuickCoding("\n头痛\n\n恶心\tBAD",reader:reader)) {
            XCTAssertTrue($0.localizedDescription.contains("第 4 行"))
        }
        #if INTERNAL_DGX
        XCTAssertFalse(DGXModel.Group.alternate.rawValue.contains("Spark"))
        #endif
        let file = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf:file.appending(path:"Sources/MedDRAApp/State/AppState.swift"),encoding:.utf8)
        XCTAssertFalse(text.contains("载入审阅草稿包（.meddra-draft.json）"))
    }
}

extension V25BlindFixTests {
    func testSameVersionSignaturesAndGlobalWriteConflicts() async throws {
        let (app,reader,_) = try workspace()
        let store = app.globalDecisionStore
        let original = try await store.save(domain:.ae,rawTerm:"头痛",lltCode:10028813,rationale:"原意见",reader:reader)
        var other = SavedDecision(domain:.ae,normalizedRawTerm:original.normalizedRawTerm,dictionaryVersion:original.dictionaryVersion,
            lltCode:10019211,ptCode:10019211,socCode:10029205,rationale:"第二版",updatedAt:Date())
        other.sourceSignature = "different"
        try await store.importJSON(JSONEncoder().encode([other]))
        let both = try await store.list()
        XCTAssertEqual(Set(both.map(\.id)),[original.id,other.id])
        let lookup = try await store.lookup(for:.init(reader:reader))
        XCTAssertEqual(lookup.matches.values.first,original)
        XCTAssertTrue(lookup.incompatible.isEmpty)
        let project = try await app.saveProject(.init(studyCode:"S",name:"Study",dictionary:.init(reader:reader)))
        try await app.selectProject(project)
        try await app.importWorkbench(document("AETERM\n头痛"))
        let rows = try await QuickCoding("头痛",reader:reader).run()
        let row = try XCTUnwrap(rows.first)
        guard case .conflict(let old,let next) = try await app.saveQuickDecision(row,toGlobal:true)
        else { return XCTFail("quick code overwrote global") }
        XCTAssertEqual(old,original)
        XCTAssertEqual(next.lltCode,10019211)
        try await app.saveQuickDecision(row,toGlobal:false).assertSaved()
        try await app.importWorkbench(document("AETERM\n头痛"))
        guard case .conflict(let before,let proposed) = try await app.saveCodingDecisionToGlobalStore(rowID:row.id)
        else { return XCTFail("worksheet overwrote global") }
        XCTAssertEqual(before,original)
        let latest = try await store.save(domain:.ae,rawTerm:"头痛",lltCode:10028813,rationale:"更新",reader:reader)
        guard case .conflict(let current,_) = try await app.confirmGlobalDecision(proposed,replacing:before)
        else { return XCTFail("stale confirmation") }
        XCTAssertEqual(current,latest)
        try await app.confirmGlobalDecision(proposed,replacing:current).assertSaved()
        let final = try await store.list()
        XCTAssertEqual(Set(final.map(\.id)),[original.id,other.id])
        XCTAssertTrue(final.contains(proposed))
        XCTAssertTrue(final.contains(other))
    }

    func testQueryAndRecentSwitchCannotBypassConflict() async throws {
        let (app,reader,_) = try workspace()
        let project = try await app.saveProject(.init(studyCode:"S",name:"Study",dictionary:.init(reader:reader)))
        try await app.selectProject(project)
        let doc = try document("AETERM,AELLTCD\n头痛,10019211")
        try await app.importWorkbench(doc)
        let first = try XCTUnwrap(app.coding.session)
        let firstRows = await first.reviewRows
        try await app.applyReview(ids:[firstRows[0].id],lltCode:nil,note:"核对",expected:XCTUnwrap(app.coding.revisionToken))
        let recent = try XCTUnwrap(app.taskShelf.active[.coding])
        try await app.importWorkbench(doc)
        let query = try XCTUnwrap(app.projectQueries.first)
        let current = try XCTUnwrap(app.coding.session)
        let batch = try XCTUnwrap(app.activeBatch)
        _ = try await app.projectStore.saveBatch(current.checkpoint(),to:project.id,expectedRevision:batch.revision)
        let rows = await current.reviewRows
        try await app.applyReview(ids:[rows[0].id],lltCode:nil,note:"新质疑",expected:XCTUnwrap(app.coding.revisionToken))
        await app.locateProjectQuery(query)
        XCTAssertTrue(app.coding.session === current)
        XCTAssertTrue(current.unsaved.value)
        XCTAssertNil(app.pendingLocation)
        XCTAssertTrue(app.coding.diagnosticBanner?.title.contains("保存失败") == true)
        do { try await app.restoreRecentSession(id:recent); XCTFail() } catch {}
        XCTAssertTrue(app.coding.session === current)
        await app.switchToProjectBatch(try XCTUnwrap(app.projectBatches.first { $0.id == first.batchID }))
        XCTAssertTrue(app.coding.session === current)
    }
}

private extension Promotion {
    func assertSaved() {
        if case .conflict = self { XCTFail("unexpected conflict") }
    }
}

extension V25BlindFixTests {
    func testFailedAndSkippedRevealThroughSearchColumnAndReviewFilters() async throws {
        let (app,_,_) = try workspace()
        try await app.importWorkbench(document("AETERM,AELLTCD\n头痛,10019211\n恶心,10028813"))
        let c = app.coding, sheet = try XCTUnwrap(c.selectedTable)
        let ids = try sheet.rows.map { try XCTUnwrap($0.coding?.id) }
        var batch = AIBatchResult()
        batch.failedIDs = [ids[1]]
        batch.skippedIDs = [ids[0]]
        c.recordAIBatchOutcome(batch:batch,eligibleBefore:ids)
        for id in c.lastAIBatchFailedIDs + c.lastAIBatchSkippedIDs {
            let index = try XCTUnwrap(ids.firstIndex(of:id)), n = index + 2
            c.tableSearch = index == 0 ? "恶心" : "头痛"
            c.tableFilters[sheet.sheetName] = [.init(columnKey:"raw.0",selectedValues:["无匹配"])]
            c.reviewFilter = .query
            c.consistencyFilterGroup = ("另一行",[])
            XCTAssertTrue(c.visibleIndices().isEmpty)
            app.locateTermIDInActiveTable(id,severity:.p1)
            XCTAssertTrue(c.visibleIndices().contains(index))
            XCTAssertEqual(c.focusedKey(for:id),OccurrenceKey(sheet:sheet.sheetName,column:0,row:n))
            XCTAssertEqual(c.selectedTermID,id)
            XCTAssertEqual(c.selectedOriginalRowsBySheet[sheet.sheetName],[n])
            XCTAssertEqual(c.rowScrollRequest?.originalRowNumber,n)
            XCTAssertEqual(c.rowPulseRequest?.originalRowNumber,n)
            XCTAssertTrue(c.isVisible(id))
        }
        c.tableSearch = "头痛"
        app.locateTermIDInActiveTable(ids[0])
        XCTAssertEqual(c.tableSearch,"头痛")
        c.showUniqueTerms = true
        app.locateTermIDInActiveTable(ids[1])
        XCTAssertTrue(c.isVisible(ids[1]))
        XCTAssertEqual(c.pendingScrollRowID,ids[1])
    }

    func testReviewErrorSecondWorksheetCoordinatesAndQuickClassification() async throws {
        let (app,reader,_) = try workspace()
        let header = "<row r=\"1\">" + XLSXFixture.inline("A1","AETERM") + XLSXFixture.inline("B1","AELLTCD") + "</row>"
        let data = "<row r=\"2\">" + XLSXFixture.inline("A2","头痛") + XLSXFixture.inline("B2","10019211") + "</row>"
        for (index,cell) in ["A3","B3"].enumerated() {
            let faulty = "<row r=\"3\"><c r=\"\(cell)\" t=\"e\"><v>#N/A</v></c></row>"
            let book = try XLSXFixture.zip(XLSXFixture.files(sheets:[
                ("SheetAlpha", XLSXFixture.sheet(header+data)), ("SheetBravo",XLSXFixture.sheet(header+data+faulty))]))
            let doc = try ListingParser.parse(data:book,filename:"review.xlsx")
            XCTAssertEqual(doc.defaultWorkbenchMode,.review)
            do {
                try await app.importWorkbench(doc,mode:.review)
                XCTFail("应阻止错误单元格导入")
            } catch let error as ListingCellError {
                XCTAssertEqual(error.sheetName,"SheetBravo")
                XCTAssertEqual(error.originalRowNumber,3)
                XCTAssertEqual(error.columnIndex,index)
                XCTAssertTrue(error.localizedDescription.contains("第 \(index + 1) 列"))
                XCTAssertFalse(error.localizedDescription.contains("#N/A"))
            }
        }
        XCTAssertThrowsError(try QuickCoding("头痛\n\n胃痛\tINVALID",reader:reader)) {
            XCTAssertEqual($0.localizedDescription,"第 3 行请按原话、分类两列粘贴")
        }
    }
}
