import XCTest

@testable import MedDRAApp
@testable import MedDRACore

@MainActor final class V24BlindFixTests: XCTestCase {
    private let sheet = "Sheet1"
    private let csv = "AETERM,MHTERM,SITEID\n头痛,发热,1\n,发热,4\n头痛,恶心,2\n发热,发热,3"
    private let modified = DecisionInput(state: .modified, lltCode: 10_033_511, note: "逐行复核")
    private func appWithA(_ dir: URL) async throws -> (AppState, CodingSession, String) {
        let app = AppState(prefsStore: .init(ephemeral: true), cache: dir)
        let reader = try V22Tests().licensed()
        app.activeReader = reader
        app.activeTab = .coding
        let document = try ListingParser.parse(data: Data(csv.utf8), filename: "A.csv")
        let listing = try ListingParser.extract(document)
        XCTAssertEqual(listing.columnOverrides.map(\.columnIndex), [0,1])
        let session = try CodingSession(listing: listing, reader: reader)
        try await session.suggestBatch()
        try app.installCoding(session, count: listing.terms.count)
        await app.coding.refreshFromSession(reader: reader)
        let id = try XCTUnwrap(app.coding.selectedTable?.rows.first?.coding?.id)
        return (app, session, id)
    }

    private func key(_ row: Int, _ column: Int = 0) -> OccurrenceKey {
        .init(sheet: sheet, column: column, row: row)
    }
    private func select(_ coding: CodingState, _ id: String, _ row: Int) {
        coding.selectedOriginalRowBySheet[sheet] = row
        coding.selectedTermID = id
    }
    private func filter(_ coding: CodingState, _ values: Set<String>) {
        coding.setFilter(.init(columnKey: "raw.2", selectedValues: values), forColumn: "raw.2", in: sheet)
    }
    private func press(_ app: AppState, _ key: String) async throws {
        let old = app.coding.revisionToken
        app.handleCodingShortcut(key)
        for _ in 0..<100 where old == app.coding.revisionToken { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotEqual(old, app.coding.revisionToken, key)
    }

    func testStoreIsReadOnlyOnReviewStateAndRefusesMixedOrStale() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (app, session, id) = try await appWithA(dir)
        let c = app.coding
        select(c,id,2)
        let before = try XCTUnwrap(c.revisionToken)
        let result = try await app.applyRowDecision(termID:id,input:modified,expected:before)
        XCTAssertEqual(result.changed,2)
        let reviewed = c.revisionToken
        try await app.saveCodingDecisionToStore(rowID:id)
        let stored = try await app.decisionStore.list()
        XCTAssertEqual(stored.map(\.lltCode),[10_033_511])
        let invalid = dir.appending(path:"blocked-store")
        let untouched = Data("not a decision file".utf8)
        try untouched.write(to:invalid)
        do {
            try await session.saveDecision(id:id,to:DecisionStore(file:invalid),expected:reviewed,displayedLLT:10_033_511)
            XCTFail("invalid store must not be replaced")
        } catch {}
        XCTAssertEqual(try Data(contentsOf:invalid),untouched)
        let token = await session.revisionToken
        XCTAssertEqual(token,reviewed)
        XCTAssertEqual(c.displayedRow(id)?.llt?.code,10_033_511)
        do {
            try await session.saveDecision(id:id,to:app.decisionStore,expected:before,displayedLLT:10_019_211)
            XCTFail("stale")
        } catch {}
        try await app.applyRowDecision(termID:id,input:.init(state:.modified,lltCode:10_019_211,note:"核对位置"),
                                       scope:.singleRow(sheetName:sheet,originalRowNumber:4))
        let mixed = try await session.detail(id:id)
        XCTAssertNil(mixed.summary.llt)
        XCTAssertNil(mixed.item.suggestion)
        XCTAssertTrue(mixed.paths.isEmpty)
        let single = try await session.detail(id:id,position:key(4))
        XCTAssertEqual(single.summary.llt?.code,10_019_211)
        XCTAssertEqual(single.item.term.occurrences.map(\.row),[4])
        select(c,id,4)
        XCTAssertEqual(c.displayedRow(id)?.llt?.code,10_019_211)
        let prior = c.revisionToken
        do { try await app.saveCodingDecisionToStore(rowID:id); XCTFail("mixed") } catch {}
        let entries = try await app.decisionStore.list()
        let after = await session.revisionToken
        XCTAssertEqual(entries,stored)
        XCTAssertEqual(after,prior)
        try await app.undoRowOverride()
        XCTAssertTrue(c.canUndoRowOverride)
        XCTAssertEqual(c.displayedRow(id)?.llt?.code,10_033_511)
        try await app.undoRowOverride()
        XCTAssertFalse(c.canUndoRowOverride)
        XCTAssertEqual(c.displayedRow(id)?.llt?.code,10_019_211)
    }

    func testVisibleShortcutsAndExactCSVBundle() async throws {
        let dir = CodingEngineTests().root()
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let (app,session,id) = try await appWithA(dir)
        let c = app.coding
        select(c,id,4)
        filter(c,["1"])
        XCTAssertNil(c.selectedTermID)
        XCTAssertNil(c.focusedKey(for:id))
        select(c,id,2)
        for (action, status) in [("r",CodingStatus.ignored),("u",.matched),("a",.adjusted)] {
            try await press(app,action)
            XCTAssertEqual(c.selectedTable?.rows[0].coding?.status,status)
            XCTAssertEqual(c.selectedTable?.rows[2].coding?.status,.matched)
            let plan = c.exportPlan(.filtered)
            XCTAssertEqual(plan.rows.map { OccurrenceKey($0.occurrence) },[key(2)])
            let bundle = try await session.exportBundle(to:dir.appending(path:action),scope:plan.scope)
            XCTAssertEqual(bundle.formalCount,status == .ignored ? 0 : 1)
            XCTAssertEqual(bundle.ignoredCount,status == .ignored ? 1 : 0)
            XCTAssertEqual(bundle.exceptionCount,0)
        }
        let scope = c.exportPlan(.filtered).scope
        let invalid: CodingScope = .positions([key(2),key(3)],expected:c.revisionToken)
        do { _ = try await session.exportCodedCSV(scope:invalid); XCTFail("blank cannot be exported") } catch {}
        try await app.applyRowDecision(termID:id,input:.init(state:.querySplit),scope:.singleRow(sheetName:sheet,originalRowNumber:2))
        do { _ = try await session.exportCodedCSV(scope:scope); XCTFail("expired preview") } catch {}
        let frozen = c.exportPlan(.filtered)
        c.clearAllColumnFilters(in:sheet)
        let bundle = try await session.exportBundle(to:dir.appending(path:"query"),scope:frozen.scope)
        XCTAssertEqual([bundle.exceptionCount,bundle.formalCount,bundle.ignoredCount],[1,0,0])
    }

    func testBatchRejectsWrongColumnOrSessionSkipsBlankAndUndoesOnce() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at:dir) }
        let (app,session,id) = try await appWithA(dir)
        let c = app.coding
        filter(c,["1","2","4"])
        c.setSort(.descending("raw.2"),in:sheet)
        XCTAssertEqual(c.visibleIndices(),[1,2,0])
        let token = try XCTUnwrap(c.revisionToken)
        let other = try XCTUnwrap(c.selectedTable?.rows[1].termIDs[1])
        let valid = RowDecisionTarget(key:key(4),termID:id)
        for bad in [RowDecisionTarget(key:key(3),termID:other),.init(key:key(3,1),termID:other),valid] {
            do { _ = try await session.applyRowBatch([valid,bad],input:.init(state:.rejected),expected:token); XCTFail() } catch {}
        }
        let wrong = CodingRevision(sessionID:token.sessionID,
            dictionary:.init(version:token.dictionary.version,sourceSignature:String(repeating:"0",count:64)),
            revision:token.revision)
        do { _ = try await session.applyRowBatch([valid],input:.init(state:.rejected),expected:wrong); XCTFail() } catch {}
        let result = try await app.applyRowBatch([.init(key:key(3),termID:nil),valid],input:.init(state:.rejected),expected:token)
        XCTAssertEqual([result.changed,result.skippedBlank],[1,1])
        XCTAssertEqual(c.revisionToken?.revision,token.revision + 1)
        let untouched = try await session.detail(id:other,position:key(3,1))
        XCTAssertEqual(untouched.item.decision.state,.pending)
        XCTAssertEqual(c.selectedTable?.rows[2].coding?.status,.ignored)
        try await app.undoRowOverride()
        XCTAssertFalse(c.canUndoRowOverride)
        let listing = try ListingParser.extract(ListingParser.parse(data:Data(csv.utf8),filename:"B.csv"))
        let second = try CodingSession(listing:listing,reader:XCTUnwrap(app.activeReader))
        try await second.suggestBatch()
        try app.installCoding(second,count:listing.terms.count)
        await c.refreshFromSession(reader:try XCTUnwrap(app.activeReader))
        do { _ = try await app.applyRowBatch([valid],input:.init(state:.rejected),expected:token); XCTFail() } catch {}
        do { _ = try await second.applyRowBatch([valid],input:.init(state:.rejected),expected:token); XCTFail() } catch {}
        XCTAssertEqual(c.selectedTable?.rows[2].coding?.status,.matched)
    }

    func testSingleExceptionClearAndUniqueBulkScope() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at:dir) }
        let (app,session,id) = try await appWithA(dir)
        let c = app.coding
        let single = try XCTUnwrap(c.selectedTable?.rows[3].coding?.id)
        let scope = RowOverrideScope.singleRow(sheetName:sheet,originalRowNumber:5)
        try await app.applyRowDecision(termID:single,input:.init(state:.querySplit),scope:scope)
        do {
            try await app.applyRowDecision(termID:single,input:.init(state:.modified,lltCode:10_033_511,note:" "))
            XCTFail()
        } catch {}
        try await app.applyRowDecision(termID:single,input:modified)
        XCTAssertEqual(c.selectedTable?.rows[3].coding?.llt?.code,10_033_511)
        try await app.applyRowDecision(termID:single,input:.init(state:.pending),scope:scope)
        XCTAssertFalse(c.selectedTable!.rows[3].isException)
        XCTAssertEqual(c.selectedTable?.rows[3].coding?.status,.matched)
        do { try await app.applyRowDecision(termID:single,input:.init(state:.pending),scope:scope); XCTFail() } catch {}
        try await app.applyRowDecision(termID:id,input:modified)
        try await app.applyRowDecision(termID:id,input:.init(state:.querySplit),scope:.singleRow(sheetName:sheet,originalRowNumber:2))
        c.showUniqueTerms = true
        let result = try await app.applyUniqueDecision(ids:[id],sheets:[sheet],overwriteExistingExceptions:false,input:.init(state:.rejected))
        XCTAssertEqual([result.changed,result.preservedExceptions],[1,1])
        XCTAssertNil(c.displayedRow(id)?.llt)
        let changed = try await app.applyUniqueDecision(ids:[id],sheets:[sheet],overwriteExistingExceptions:true,input:.init(state:.rejected))
        XCTAssertEqual(changed.changed,1)
        let group = try await session.detail(id:id)
        XCTAssertEqual(group.summary.status,.ignored)
        let rows = await session.effectiveOccurrenceSnapshot(scope:.ids([id]))
        XCTAssertEqual(rows.map(\.row.status),[.ignored,.ignored])
        XCTAssertFalse(rows.contains(where:\.isException))
    }

    func testColumnIdentityVisibilitySortAndDrillRestore() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at:dir) }
        let (app,_,id) = try await appWithA(dir)
        let c = app.coding
        c.codingTypeFilter = .ae
        select(c,id,2)
        let oldRevision = c.tableRevision
        c.targetColumns[sheet] = 1
        XCTAssertNil(c.selectedTable)
        XCTAssertNil(c.selectedTermID)
        XCTAssertGreaterThan(c.tableRevision,oldRevision)
        await c.refreshTables()
        let mh = try XCTUnwrap(c.selectedTable?.rows[0].coding?.id)
        XCTAssertEqual(c.targetColumnIndex,1)
        XCTAssertTrue(c.isVisible(mh))
        XCTAssertFalse(c.isVisible(id))
        filter(c,["1"])
        c.setSort(.descending("raw.2"),in:sheet)
        c.showUniqueTerms = true
        XCTAssertTrue(c.isVisible(mh))
        let source = c.filteredUniqueRows().map(\.id)
        c.toggleSort(column:.rawTerm)
        let asc = c.filteredUniqueRows().map(\.rawTerm)
        c.toggleSort(column:.rawTerm)
        XCTAssertEqual(c.filteredUniqueRows().map(\.rawTerm),asc.reversed())
        c.toggleSort(column:.rawTerm)
        XCTAssertEqual(c.filteredUniqueRows().map(\.id),source)
        c.triageFilter = .localConfirmed
        c.tableSearch = "头痛"
        c.scrollOriginBySheet[sheet] = CGPoint(x:31,y:101)
        c.drillDownToRowView(termID:id,rawTerm:"头痛")
        await c.refreshTables()
        XCTAssertEqual(c.visibleIndices(),[0,2])
        XCTAssertEqual(c.drillPositions.count,2)
        c.clearAllColumnFilters(in:sheet)
        c.scrollOriginBySheet.removeAll()
        app.navigateBack()
        await c.refreshTables()
        XCTAssertTrue(c.showUniqueTerms)
        XCTAssertEqual(c.targetColumnIndex,1)
        XCTAssertEqual(c.triageFilter,.localConfirmed)
        XCTAssertEqual(c.tableSearch,"头痛")
        XCTAssertEqual(c.filters(for:sheet).first?.selectedValues,["1"])
        guard case .descending("raw.2") = c.sort(for:sheet) else { return XCTFail() }
        XCTAssertEqual(c.scrollOriginBySheet[sheet],CGPoint(x:31,y:101))
    }
}

extension V24BlindFixTests {
    func testExpandedFrozenWidthRequiresAllColumnsAndRightPane() {
        XCTAssertEqual(CodingState.frozenWidth(container:1148,requested:560,content:802),802)
        XCTAssertNil(CodingState.frozenWidth(container:960,requested:640,content:802))
        XCTAssertEqual(CodingState.frozenWidth(container:1148,requested:400,content:396),400)
    }

    func testOneUndoForMoreThanTwentyRows() async throws {
        let doc = try ListingParser.parse(data:Data(("AETERM\n"+String(repeating:"头痛\n",count:25)).utf8),filename:"batch.csv")
        let session = try CodingSession(listing:ListingParser.extract(doc),reader:V22Tests().licensed())
        try await session.suggestBatch()
        let before = await session.tableSnapshot(targetColumns:[:])
        let targets = before.effective.map { RowDecisionTarget(key:.init($0.occurrence),termID:$0.row.id) }
        let result = try await session.applyRowBatch(targets,input:.init(state:.rejected),expected:before.token)
        XCTAssertEqual(result.changed,25)
        try await session.undoRowOverride()
        let after = await session.tableSnapshot(targetColumns:[:])
        XCTAssertFalse(after.canUndo)
        XCTAssertEqual(before.effective.map(\.decision),after.effective.map(\.decision))
    }
}

extension V24BlindFixTests {
    func testSheetDecisionSurvivesDraftAndClearingAnException() async throws {
        let reader = try V22Tests().licensed()
        let doc = try ListingParser.parse(data:Data(csv.utf8),filename:"A.csv")
        let listing = try ListingParser.extract(doc)
        let session = try CodingSession(listing:listing,reader:reader)
        try await session.suggestBatch()
        let id = try XCTUnwrap(listing.terms.first?.id)
        try await session.applyDecision(termID:id,input:modified,scope:.allMatchingInSheet(sheetName:sheet,termID:id))
        let single = RowOverrideScope.singleRow(sheetName:sheet,originalRowNumber:4)
        try await session.applyDecision(termID:id,input:.init(state:.querySplit),scope:single)
        let bytes = try await session.encodeDraftPack()
        guard case .ready(let draft) = try DraftPack.decodeDraftPack(bytes,currentRelease:reader.dictionaryVersion,
                                                                   currentSignature:reader.sourceSignature) else { return XCTFail() }
        let restored = try CodingSession(draft:draft,reader:reader)
        try await restored.bindOriginal(listing)
        try await restored.suggestBatch()
        try await restored.applyDecision(termID:id,input:.init(state:.pending),scope:single)
        let effective = await restored.effectiveOccurrenceSnapshot(scope:.ids([id]))
        XCTAssertEqual(effective.map(\.row.llt?.code),[10_033_511,10_033_511])
        XCTAssertTrue(effective.allSatisfy { !$0.isException })
    }

    func testCrossSheetUniqueDecisionsAndFilteredExportStayInScope() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at:dir) }
        let reader = try CodingEngineTests().fixture(dir)
        let xml = XLSXFixture.sheet("<row r=\"1\">" + XLSXFixture.inline("A1","AETERM") + "</row>" +
            "<row r=\"2\">" + XLSXFixture.inline("A2","恶心") + "</row>")
        let source = dir.appending(path:"sheets.xlsx")
        try XLSXFixture.zip(XLSXFixture.files(sheets:[("AE",xml),("AE2",xml)])).write(to:source)
        let listing = try ListingParser.extract(ListingParser.parse(url:source))
        let session = try CodingSession(listing:listing,reader:reader)
        try await session.suggestBatch()
        let app = AppState(prefsStore:.init(ephemeral:true),cache:dir)
        app.activeReader = reader
        try app.installCoding(session,count:listing.terms.count)
        let c = app.coding
        await c.refreshFromSession(reader:reader)
        c.showUniqueTerms = true
        c.uniqueSheetScope = "AE2"
        let id = try XCTUnwrap(c.filteredUniqueRows().first?.id)
        try await app.applyUniqueDecision(ids:[id],sheets:["AE2"],overwriteExistingExceptions:false,input:.init(state:.rejected))
        let preview = c.exportPlan(.filtered)
        XCTAssertEqual(preview.rows.map(\.occurrence.sheet),["AE2"])
        let bundle = try await session.exportBundle(to:dir.appending(path:"only2"),scope:preview.scope)
        XCTAssertEqual([bundle.formalCount,bundle.ignoredCount],[0,1])
        let other = try await session.detail(id:id,sheetName:"AE")
        XCTAssertEqual(other.summary.status,.matched)
        c.uniqueSheetScope = nil
        XCTAssertNil(c.displayedRow(id)?.llt)
        c.drillDownToRowView(termID:id,rawTerm:"恶心")
        XCTAssertEqual(Set(c.drillPositions.map(\.sheet)),["AE","AE2"])
    }
}
