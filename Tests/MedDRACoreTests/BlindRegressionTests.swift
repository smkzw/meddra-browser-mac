import XCTest
@testable import MedDRAApp
@testable import MedDRACore

final class BlindRegressionTests: XCTestCase {
    private func document(_ csv: String) throws -> ListingDocument {
        try ListingParser.parse(data: Data(csv.utf8), filename: "synthetic.csv")
    }

    func testFourDomainsAndAuditOnlyDefaults() throws {
        let doc = try document("AETERM,MHTERM,SHTERM,PRTRT,AELLTCD\n头痛,头痛,手术,治疗,10019211")
        let selection = doc.defaultCodingSelection()
        XCTAssertEqual(selection.map(\.codingType), [.ae, .mh, .sh, .pr])
        XCTAssertEqual(doc.focusGroup.codingCoreSheets.first?.suggestedColumns, selection)
        XCTAssertEqual(doc.defaultAuditSelection(), ["Sheet1"])
        let verified = try ListingParser.prepareSelection(doc, sheetNames: Set(selection.map(\.sheetName)))
        let listing = try ListingParser.extract(verified, columnOverrides: selection)
        XCTAssertEqual(listing.occurrenceCount, 4)
        XCTAssertEqual(listing.terms.map(\.codingType), [.ae, .mh, .sh, .pr])
        let audit = try document("SITEID,AELLTCD\n123,10019211")
        XCTAssertTrue(audit.defaultCodingSelection().isEmpty)
        XCTAssertTrue(audit.focusGroup.codingCoreSheets.isEmpty)
        XCTAssertEqual(audit.defaultAuditSelection(), ["Sheet1"])
        XCTAssertTrue(try document("AETERM\n头痛").defaultAuditSelection().isEmpty)
    }

    func testPreviewPreservesTermsAndMasksIdentifiersBeforeClipping() throws {
        for raw in ["2型糖尿病", "II型糖尿病", "COVID-19", "H1N1感染", "Cough", "10019211"] {
            let doc = try document("AETERM\n" + raw)
            XCTAssertEqual(doc.focusGroup.samples.values.first, [raw])
        }
        for raw in ["patient@example.org", "13812345678", "11010119800101001X", "110101800101001",
                    "SUBJ-1234567", "受试者编号：12345678", "S-001-00001", "001-000123"] {
            let doc = try document("AETERM\n" + raw)
            XCTAssertEqual(doc.focusGroup.samples.values.first, ["••"])
        }
        let prefix = String(repeating: "痛", count: 31)
        XCTAssertEqual(try document("AETERM\n" + prefix + "test@example.org").focusGroup.samples.values.first, [prefix + "••"])
    }

    func testLiteralCurrentSameParentAndEnglishIdentity() async throws {
        let reader = try V22Tests().licensed()
        let terms = ["头晕","发热","咳嗽","皮疹","荨麻疹","血小板计数升高","Cough","Coughing"]
        let listing = try ListingParser.extract(document("AETERM\n" + terms.joined(separator: "\n")))
        let session = try CodingSession(listing: listing, reader: reader)
        try await session.suggestBatch()
        let rows = await session.summaries(scope: .all)
        XCTAssertEqual(rows.map(\.rawTerm), terms)
        XCTAssertEqual(rows.compactMap { $0.llt?.code }, [10013573,10037660,10011224,10037844,10046735,10051608,10011224,10011232])
        XCTAssertTrue(rows.allSatisfy { $0.status == .matched && $0.risk == .ok })
        XCTAssertEqual(rows.map(\.samePTDuplicateCount), [2,3,2,3,5,2,2,2])
        XCTAssertEqual(rows.last?.sameNameCodes, [10011224,10011232])
        let csv = try await session.exportCodedCSV()
        XCTAssertEqual(try ListingParser.parse(data: csv, filename: "coded.csv").summaries.first?.dataRowCount, 8)
        let result = try await session.acceptExactMatches()
        XCTAssertEqual(result.acceptedCount, 8)
    }

    func testSameParentStableFallbackExportsWithoutBatchConfirmation() async throws {
        let reader = try V22Tests().licensed()
        let quick = try QuickCoding("气短", reader: reader)
        let rows = try await quick.run()
        XCTAssertEqual(rows.first?.status, .matched)
        XCTAssertEqual(rows.first?.llt?.code, 10001529)
        XCTAssertEqual(rows.first?.pt?.code, 10013968)
        let csv = try await quick.session.exportCodedCSV()
        XCTAssertEqual(try ListingParser.parse(data: csv, filename: "coded.csv").summaries.first?.dataRowCount, 1)
        let result = try await quick.session.acceptExactMatches()
        XCTAssertEqual(result.acceptedCount, 0)
    }

    func testLiteralDifferentParentsBlockedAndEnglishFallbackWithoutPTCode() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fixture = try HierarchySMQTests().fixture(dir)
        for (lang, root) in fixture.directories {
            let file = root.appending(path: "llt.asc")
            let additions = [
                ("10000881", "同名甲", "Alternate", "10000100"), ("10000882", "同名甲", "Nausea", "10000100"),
                ("10000883", "同名乙", "One", "10000100"), ("10000884", "同名乙", "Two", "10000101"),
                ("10000886", "同名丙", "Other six", "10000100"), ("10000885", "同名丙", "Other five", "10000100")
            ].map { "\($0.0)$\(lang == "zh" ? $0.1 : $0.2)$\($0.3)$$$$$$$Y$$\n" }.joined()
            let text = try String(contentsOf: file, encoding: .utf8)
            try (text + additions).write(to: file, atomically: true, encoding: .utf8)
        }
        let release = try XCTUnwrap(DictionaryDiscovery.scan(roots: [dir]).releases.first)
        let index = dir.appending(path: "test.mdx2")
        try Mdx2Builder.build(release: release, destination: index)
        let quick = try QuickCoding("同名甲\n同名乙\n同名丙", reader: Mdx2Reader(url: index))
        let rows = try await quick.run()
        XCTAssertEqual(rows.map(\.status), [.matched, .attention, .matched])
        XCTAssertEqual(rows.first?.llt?.code, 10000882)
        XCTAssertEqual(rows.last?.llt?.code, 10000885)
        XCTAssertEqual(rows[1].risk, .p2)
        XCTAssertEqual(rows[1].sameNameCodes, [10000883,10000884])
        let result = try await quick.session.acceptExactMatches()
        XCTAssertEqual(result.acceptedCount, 1)
        XCTAssertEqual(result.skipped.map(\.termID), [rows[1].id, rows[2].id])
        let stable = try await quick.session.detail(id: rows[2].id)
        XCTAssertEqual(stable.item.suggestion?.hits.first?.literalSelection, .stableOrder)
    }

    @MainActor private func app(_ dir: URL) async throws -> AppState {
        let app = AppState(prefsStore: PreferencesStore(ephemeral: true), cache: dir)
        app.activeReader = try V22Tests().licensed()
        app.activeTab = .coding
        let doc = try document("AETERM,MHTERM\n头痛,头痛\n恶心呕吐,\n咳嗽,")
        app.coding.document = doc
        await app.applyColumnMapping(overrides: doc.defaultCodingSelection(), metaColumns: [])
        return app
    }

    @MainActor func testDomainSwitchInvalidatesShortcutsInspectorAndQueuedWrite() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try await app(dir)
        let c = app.coding
        let session = try XCTUnwrap(c.session)
        let ae = try XCTUnwrap(c.filteredRowSummaries().first?.id)
        app.toggleCodingLLTInspector(rowID: ae)
        XCTAssertNotNil(app.inspectorSelection)
        c.selectedRowIDs = [ae]
        app.handleCodingShortcut("R")
        c.selectDomain(.mh)
        XCTAssertNil(c.selectedTermID)
        XCTAssertNil(c.inspectorOwnerTermID)
        XCTAssertNil(app.inspectorSelection)
        XCTAssertTrue(c.selectedRowIDs.isEmpty)
        XCTAssertEqual(c.pagedRows.map(\.codingType), [.mh])
        c.selectedTermID = ae
        for key in ["A","E","R","U"] { app.handleCodingShortcut(key) }
        XCTAssertNil(c.recodeTarget)
        await app.loadCodingRowDetail(id: ae)
        XCTAssertNil(c.activeRowDetail)
        let changed = await app.applyCodingDecision(termID: ae, input: .init(state: .modified, lltCode: 10011224, note: "复核"))
        XCTAssertFalse(changed)
        c.selectedRowIDs = [ae]
        await app.applyBatchDecisionToSelected(state: .rejected)
        await app.executeBatchAcceptExact(termIDs: [ae])
        let snap = await session.snapshot()
        XCTAssertTrue(snap.items.allSatisfy { $0.decision.state == .pending })
        XCTAssertNil(c.activeRowDetail)
    }

    @MainActor func testAllFilterChangesInvalidateHiddenFocusSynchronously() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try await app(dir)
        let c = app.coding
        let id = try XCTUnwrap(c.filteredRowSummaries().first?.id)
        let filters: [() -> Void] = [
            { c.statusGroupFilter = .attention }, { c.riskFilter = .compound }, { c.socFilter = 1 },
            { c.diffFilter = .added }, { c.tableSearch = "不存在的原话" }
        ]
        for filter in filters {
            c.clearExtraFilters()
            app.toggleCodingLLTInspector(rowID: id)
            c.selectedRowIDs = [id]
            for _ in 0..<100 where c.activeRowDetail == nil { try await Task.sleep(for: .milliseconds(2)) }
            XCTAssertNotNil(c.activeRowDetail)
            filter()
            XCTAssertNil(c.selectedTermID)
            XCTAssertNil(c.inspectorOwnerTermID)
            XCTAssertNil(c.activeRowDetail)
            XCTAssertNil(app.inspectorSelection)
            XCTAssertFalse(c.isLoadingRowDetail)
            XCTAssertTrue(c.selectedRowIDs.isEmpty)
            XCTAssertFalse(c.scopedIDs([id]).contains(id))
            XCTAssertEqual(c.pagedRows.map(\.id), c.allFilteredRowIDs())
        }
    }

    @MainActor func testVisibleBatchAndExportRanges() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try await app(dir)
        let c = app.coding
        let session = try XCTUnwrap(c.session)
        c.statusGroupFilter = .attention
        let ids = c.scopedIDs(nil)
        XCTAssertEqual(ids.count, 1)
        XCTAssertEqual(c.snapshotIDs(.domain).count, 3)
        XCTAssertEqual(c.snapshotIDs(.all).count, 4)
        XCTAssertEqual(c.filteredRowSummaries().map(\.id), ids)
        let frozen = c.exportScope(.filtered)
        await app.executeBatchAcceptExact()
        let snap = await session.snapshot()
        XCTAssertEqual(snap.summary.accepted, 0)
        c.selectedRowIDs = Set(c.snapshotIDs(.all))
        XCTAssertEqual(c.snapshotIDs(.selected), ids)
        await app.applyBatchDecisionToSelected(state: .querySplit, note: "请核实")
        let after = await session.snapshot()
        XCTAssertEqual(after.items.filter { $0.decision.state != .pending }.map(\.term.id), ids)
        XCTAssertTrue(c.allFilteredRowIDs().isEmpty)
        let data = try await session.exportExceptionsCSV(scope: frozen)
        XCTAssertEqual(try ListingParser.parse(data: data, filename: "frozen.csv").summaries.first?.dataRowCount, 1)
        c.statusGroupFilter = .matched
        let first = try XCTUnwrap(c.allFilteredRowIDs().first)
        c.selectedTermID = first
        let changed = await app.applyCodingDecision(termID: first, input: .init(state: .rejected))
        XCTAssertTrue(changed)
        XCTAssertNil(c.selectedTermID)
        XCTAssertFalse(c.isVisible(first))
    }
}

extension BlindRegressionTests {
    @MainActor func testTmpParentAndSymlinkReleaseSelection() async throws {
        let root = URL(fileURLWithPath: "/tmp", isDirectory: true).appending(path: UUID().uuidString)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let bilingual = root.appending(path: "both")
        let mono = root.appending(path: "mono")
        let fixture = HierarchySMQTests()
        _ = try fixture.fixture(bilingual)
        let other = try fixture.fixture(root.appending(path: "other"), version: "29.0")
        try fm.createDirectory(at: mono, withIntermediateDirectories: true)
        let zh = try XCTUnwrap(other.directories["zh"])
        try fm.copyItem(at: zh, to: mono.appending(path: zh.lastPathComponent))
        let link = root.appending(path: "link")
        try fm.createSymbolicLink(at: link, withDestinationURL: mono)
        let app = AppState(prefsStore: PreferencesStore(ephemeral: true), cache: root.appending(path: "cache"))
        app.addRoots([bilingual])
        await app.scanTask?.value
        await app.buildTask?.value
        XCTAssertEqual(app.activeReader?.dictionaryVersion, "29.1")
        XCTAssertTrue(app.selectedRelease?.isBilingual == true)
        app.addRoots([mono])
        await app.scanTask?.value
        await app.buildTask?.value
        XCTAssertEqual(app.activeReader?.dictionaryVersion, "29.0")
        XCTAssertEqual(app.selectedRelease?.languageDisplayLabel, "中文")
        let previous = app.activeReader
        app.addRoots([link, mono.resolvingSymlinksInPath()])
        await app.scanTask?.value
        XCTAssertEqual(app.roots.count, 2)
        XCTAssertTrue(previous === app.activeReader)
        app.removeRoot(link)
        await app.scanTask?.value
        await app.buildTask?.value
        XCTAssertEqual(app.activeReader?.dictionaryVersion, "29.1")
    }

    @MainActor func testAuditScopeUsesDomainRiskSearchAndSelection() throws {
        let root = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = AppState(prefsStore: PreferencesStore(ephemeral: true), cache: root)
        let doc = try document("AETERM,AELLTCD,MHTERM,MHLLTCD\n头痛,10019211,头痛,10019211\n咳嗽,99999999,,")
        app.audit = try AuditEngine(document: doc, reader: V22Tests().licensed())
        app.auditDomainFilter = .ae
        app.auditRiskFilter = .p0
        let all = app.auditRows(in: .all)
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(app.auditRows(in: .domain).count, 2)
        XCTAssertEqual(app.auditRows(in: .filtered).map(\.rawTerm), ["咳嗽"])
        app.auditSearch = "头痛"
        XCTAssertTrue(app.auditRows(in: .selected, selected: Set(all.map(\.id))).isEmpty)
    }
}

extension BlindRegressionTests {
    @MainActor func testInheritanceRespectsFilteredRowsAndRejectsHiddenSelection() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let app = try await app(dir)
        let c = app.coding
        let session = try XCTUnwrap(c.session)
        let baseline = dir.appending(path: "prior.csv")
        try await session.exportCodedCSV(scope: .all).write(to: baseline)
        let summary = try await app.compareBaseline(url: baseline)
        XCTAssertEqual(summary.eligible, 3)
        c.tableSearch = "咳嗽"
        let hidden = try XCTUnwrap(c.rowSummaries.first { $0.rawTerm == "头痛" }?.id)
        do {
            _ = try await app.applyInheritedDecisions(termIDs: [hidden])
            XCTFail("Hidden row should not be inherited")
        } catch CodingError.invalidDecision {}
        let count = try await app.applyInheritedDecisions()
        XCTAssertEqual(count, 1)
        let snapshot = await session.snapshot()
        XCTAssertEqual(snapshot.items.filter { $0.decision.inheritedFromBaseline }.map(\.term.rawTerm), ["咳嗽"])
    }

    @MainActor func testSessionReplacementAndVisibleRowsBeyondFirstPage() async throws {
        let dir = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let app = try await app(dir)
        let c = app.coding
        c.pageSize = 1
        await c.loadCurrentPage()
        let id = try XCTUnwrap(c.filteredRowSummaries().last?.id)
        XCTAssertFalse(c.pagedRows.contains { $0.id == id })
        c.selectedTermID = id
        XCTAssertEqual(c.selectedModel?.rawTerm, "咳嗽")
        app.handleCodingShortcut("E")
        XCTAssertEqual(c.recodeTarget?.termID, id)
        let old = try XCTUnwrap(c.session)
        let reader = try XCTUnwrap(app.activeReader)
        c.session = try QuickCoding("咳嗽", reader: reader).session
        XCTAssertNil(c.recodeTarget)
        XCTAssertNil(c.selectedTermID)
        XCTAssertFalse(c.isVisible(id))
        do {
            _ = try await c.withVisibleRows([id], session: old) {
                try await old.applyDecision(termID: id, input: .init(state: .rejected))
            }
            XCTFail("Replaced session must not be editable")
        } catch CodingError.superseded {}
        let snapshot = await old.snapshot()
        XCTAssertEqual(snapshot.summary.rejected, 0)
    }
}
