import XCTest

@testable import MedDRAApp
@testable import MedDRACore

final class V22Tests: XCTestCase {
    func licensed() throws -> Mdx2Reader {
        guard let path = ProcessInfo.processInfo.environment["MEDDRA_EXISTING_INDEX"] else { throw XCTSkip("需授权索引") }
        return try Mdx2Reader(url: URL(fileURLWithPath: path))
    }

    @MainActor func testAddedReleaseWinsAndLateScanCannotRevertSelection() async throws {
        let root = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        let old = try HierarchySMQTests().fixture(root)
        let lower = try HierarchySMQTests().fixture(root, version: "29.0")
        let app = AppState(prefsStore: PreferencesStore(ephemeral: true), cache: root.appending(path: "cache"))
        app.addRoots(Array(old.directories.values))
        await app.scanTask?.value
        await app.buildTask?.value
        XCTAssertEqual(app.selectedRelease?.languageDisplayLabel, "中英双语")
        app.addRoots([lower.directories["zh"]!])
        await app.scanTask?.value
        XCTAssertTrue(app.isSwitchingRelease || app.selectedRelease?.version == "29.0")
        XCTAssertFalse(app.isBuildingIndex)
        await app.buildTask?.value
        XCTAssertEqual(app.selectedRelease?.version, "29.0")
        XCTAssertEqual(app.selectedRelease?.languageDisplayLabel, "中文")
        let previous = app.activeReader
        app.search.query = "保留"
        app.addRoots([lower.directories["zh"]!])
        await app.scanTask?.value
        XCTAssertTrue(app.activeReader === previous)
        XCTAssertEqual(app.search.query, "保留")
        app.addRoots([lower.directories["en"]!])
        await app.scanTask?.value
        await app.buildTask?.value
        XCTAssertEqual(app.selectedRelease?.languageDisplayLabel, "中英双语")
        XCTAssertFalse(app.activeReader === previous)
        app.removeRoot(lower.directories["zh"]!)
        await app.scanTask?.value
        await app.buildTask?.value
        XCTAssertEqual(app.selectedRelease?.languageDisplayLabel, "英文")
        app.addRoots([lower.directories["zh"]!])
        app.selectRelease(old)
        await app.scanTask?.value
        await app.buildTask?.value
        XCTAssertEqual(app.activeReader?.dictionaryVersion, "29.1")
        app.addRoots([lower.directories["zh"]!])
        app.cancelBuild()
        await app.scanTask?.value
        XCTAssertEqual(app.activeReader?.dictionaryVersion, "29.1")
    }

    func testOrderedCoverageAndExactPriority() throws {
        let reader = try licensed()
        let engine = SearchEngine(reader: reader)
        var options = SearchOptions()
        options.levels = [.llt]
        options.limit = 1
        let expected: [String: Set<UInt32>] = [
            "血小板升高": [10_051_608, 10_056_923], "白细胞升高": [10_021_695, 10_047_943, 10_048_553],
            "中性粒细胞降低": [10_029_366], "血红蛋白下降": [10_018_884], "肌酐升高": [10_005_483], "血小板上升": [10_051_608, 10_056_923],
        ]
        for (raw, codes) in expected {
            let hits = engine.search(raw, options: options).hits
            XCTAssertEqual(Set(hits.map(\.term.code)), codes, raw)
            XCTAssertTrue(hits.allSatisfy { $0.term.current && !$0.term.en.isEmpty && !$0.isEligibleForExactBatchAccept })
        }
        for text in ["转氨酶升高", "尿酸升高", "血糖升高", "血小板减少", "血小板异常"] {
            let hit = engine.search(text, options: options).hits.first
            XCTAssertEqual(hit?.term.zh, text)
            XCTAssertEqual(hit?.matchChannel, .c0)
            XCTAssertEqual(hit?.score, 100)
        }
        XCTAssertFalse(engine.search("未见升高").hits.contains { $0.term.zh.hasSuffix("升高") })
        XCTAssertFalse(engine.search("尿肌酐").hits.contains { $0.term.code == 10_005_483 })
        XCTAssertFalse(engine.search("血小板增多").hits.contains { [10_051_608, 10_056_923].contains($0.term.code) })
    }

    @MainActor func testScopedDeltaAndExports() async throws {
        let reader = try licensed()
        let root = CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let doc = try ListingParser.parse(
            data: Data("AETERM,MHTERM,SHTERM,PRTRT,姓名,AELLTCD\n头痛,头痛,头痛,头痛,PRIVATE,10019211\n血小板升高,白细胞升高,,,SECRET,".utf8),
            filename: "test.csv")
        XCTAssertEqual(doc.suggestedColumns.map(\.codingType), [.ae, .mh, .sh, .pr])
        XCTAssertEqual(doc.focusGroup.coreSheets.count, 1)
        XCTAssertNil(doc.focusGroup.samples[.init(sheetName: "Sheet1", columnIndex: 4)])
        let app = AppState(prefsStore: PreferencesStore(ephemeral: true), cache: root)
        app.activeReader = reader
        app.coding.document = doc
        await app.applyColumnMapping(overrides: doc.suggestedColumns, metaColumns: [])
        let session = try XCTUnwrap(app.coding.session)
        let rows = await session.summaries(scope: .all)
        XCTAssertEqual(rows.map(\.status), [.matched, .matched, .matched, .matched, .attention, .attention])
        XCTAssertEqual(rows.last?.sameNameCount, 3)
        app.coding.codingTypeFilter = .sh
        await app.executeBatchAcceptExact()
        let snap = await session.snapshot()
        XCTAssertEqual(snap.items.filter { $0.decision.state == .accepted }.map(\.term.codingType), [.sh])
        let before = await session.viewRevision
        let ok = await app.applyCodingDecision(
            termID: rows[2].id, input: .init(state: .modified, lltCode: 10_028_813, note: "复核"))
        XCTAssertTrue(ok)
        XCTAssertEqual(app.coding.lastDelta?.revision, before + 1)
        XCTAssertEqual(app.coding.lastDelta?.domainIndex, 0)
        XCTAssertEqual(app.coding.rowSummaries[2].llt?.code, 10_028_813)
        XCTAssertEqual(app.coding.rowSummaries[3], rows[3])
        let detail = try await session.detail(id: rows[2].id)
        XCTAssertFalse(detail.paths.isEmpty)
        let stats = await session.statistics(scope: .domain(.sh))
        XCTAssertEqual(stats[.adjusted], 1)
        for d in [CodingType.ae, .mh, .sh, .pr] {
            let bytes = try await session.exportCodedCSV(scope: .domain(d))
            let parsed = try ListingParser.parse(data: bytes, filename: "coded.csv")
            XCTAssertEqual(parsed.summaries.first?.dataRowCount, 1)
            let col = try XCTUnwrap(parsed.summaries[0].columns.first { $0.name == "TERM_TYPE" })
            XCTAssertEqual(parsed.sheets.first?.rows.first?.cells[col.index], d.rawValue)
        }
        let bundle = try await session.exportBundle(to: root.appending(path: "out"), scope: .all)
        let baseline = try CodingBaseline.load(from: bundle.codedCSV)
        let compared = try await session.compareBaseline(baseline)
        XCTAssertEqual(compared.unchangedInherited, 4)
    }

    func testAuditNamesCodesAndConsistency() async throws {
        let reader = try licensed()
        func audit(_ text: String) throws -> AuditEngine {
            try AuditEngine(document: ListingParser.parse(data: Data(text.utf8), filename: "audit.csv"), reader: reader)
        }
        let review = try audit(
            """
            AETERM,AELLTCD,AELLT,AEPTCD,AESOCCD
            头痛,10019211,头痛,10019211,
            头痛,10028813,恶心,10028813,
            血糖升高,10042447,,,
            头痛,10019211,恶心,,
            头痛,10019211,,10028813,
            头痛,10019211,,,10022891
            无码,99999999,,,
            未编码,,,,
            恶心呕吐,10028813,,,
            血小板降低,10051608,,,
            """)
        XCTAssertEqual(review.rows.map(\.risk), [.ok, .p2, .p0, .p0, .p0, .p0, .p0, .p1, .p1, .p1])
        let names = try audit("AETERM,AELLT,AEDECOD,AEBODSYS\n血小板升高,血小板计数升高,血小板计数升高,各类检查\n头痛,Headache,Headache,\n头痛,,头痛,")
        XCTAssertEqual(names.rows.map(\.risk), [.p2, .ok, .p2])
        XCTAssertEqual(names.rows.first?.candidates.count, 2)
        let numeric = try audit("MHTERM,LLT_CODE,PT_CODE,SOC_CODE\n头痛,10019211,10019211,")
        XCTAssertEqual(numeric.rows.first?.risk, .ok)
        let original = try audit("AETERM,AELLTCD\n头痛,10019211\n头痛,10028813\n恶心,10028813")
        let groups = await original.consistency()
        XCTAssertEqual(groups.count, 2)
        let ids = Set(original.rows.prefix(2).map(\.id))
        try await original.apply(ids: ids, lltCode: 10_019_211)
        let after = await original.consistency()
        XCTAssertTrue(after.isEmpty)
        await original.undo()
        let undone = await original.consistency()
        XCTAssertEqual(undone.count, 2)
        try await original.apply(ids: [original.rows[1].id], lltCode: nil, note: "=danger")
        let data = try await original.csv(ids: ids, queriesOnly: true)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("'=danger"))
        XCTAssertEqual(text.components(separatedBy: "\r\n").count, 3)
        for field in CSVExporter.standard + Array(ListingParser.clinicalColumns.dropFirst()) {
            XCTAssertTrue(text.contains("\"" + field + "\""))
        }
    }

    func testDecisionReuseAndQuickOrder() async throws {
        let h = CodingEngineTests()
        let dir = h.root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try h.fixture(dir)
        let file = dir.appending(path: "decisions.json")
        let store = DecisionStore(file: file)
        let saved = try await store.save(domain: .ae, rawTerm: "原话甲", lltCode: 10_000_100, rationale: "核实", reader: reader)
        let quick = try QuickCoding("原话甲\n原话甲\tMH\n原话甲\n=CMD", reader: reader)
        let rows = try await quick.run(store: store)
        XCTAssertEqual(rows.map(\.status), [.matched, .attention, .matched, .attention])
        XCTAssertEqual(rows[0].source, "决策库")
        XCTAssertEqual(rows[0].id, rows[2].id)
        let text = await quick.tsv()
        XCTAssertTrue(text.contains("'=CMD"))
        XCTAssertEqual(text.components(separatedBy: "\r\n").count, 4)
        await quick.session.clearAutomaticCache()
        let data = try await DecisionStore(file: file).exportJSON()
        try await store.delete(id: saved.id)
        try await store.importJSON(data)
        let list = try await store.list(text: "原话", domain: .ae)
        XCTAssertEqual(list, [saved])
        let old = try h.fixture(dir, version: "29.0")
        let newRun = try QuickCoding("原话甲", reader: old)
        let validated = try await newRun.run(store: store)
        XCTAssertEqual(validated.first?.status, .attention)
        let conflict = String(decoding: data, as: UTF8.self).replacingOccurrences(
            of: "\"ptCode\":10000100", with: "\"ptCode\":10000101")
        do { try await store.importJSON(Data(conflict.utf8)); XCTFail("conflict overwritten") }
        catch is DecisionConflict {}
        // Exercise the existing malformed hierarchy check in an empty store.
        try await store.delete(id:saved.id)
        try await store.importJSON(Data(conflict.utf8))
        let invalid = try await QuickCoding("原话甲", reader: reader).run(store: store)
        XCTAssertEqual(invalid.first?.status, .attention)
        XCTAssertEqual(invalid.first?.risk, .p0)
    }
}

extension V22Tests {
    func testLegacyProcedureDraftAndNoImplicitMixedActions() async throws {
        let helper = CodingEngineTests()
        let dir = helper.root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try helper.fixture(dir)
        let doc = try ListingParser.parse(data: Data("SHTERM,PRTRT\n恶心,恶心".utf8), filename: "old.csv")
        let overrides = doc.suggestedColumns.map {
            ColumnOverride(sheetName: $0.sheetName, columnIndex: $0.columnIndex, codingType: .procedure)
        }
        let listing = try ListingParser.extract(doc, columnOverrides: overrides)
        let legacy = try CodingSession(listing: listing, reader: reader)
        try await legacy.applyDecision(termID: listing.terms[0].id, input: .init(state: .accepted, lltCode: 10_000_100))
        let bytes = try await legacy.encodeDraftPack()
        var v1 = try XCTUnwrap(JSONSerialization.jsonObject(with:bytes) as? [String:Any])
        v1["schemaVersion"] = 1
        v1.removeValue(forKey:"overrides")
        v1.removeValue(forKey:"fingerprint")
        var old = String(decoding:try JSONSerialization.data(withJSONObject:v1),as:UTF8.self)
        for domain in ["SH", "PR"] {
            let range = try XCTUnwrap(old.range(of: "\"sourceDomain\":\"PROCEDURE\""))
            old.replaceSubrange(range, with: "\"sourceDomain\":\"\(domain)\"")
        }
        let url = dir.appending(path: "old.meddra-draft.json")
        try Data(old.utf8).write(to: url)
        let fromFile = try await DraftPack.decodeDraftPack(
            url: url, currentRelease: reader.dictionaryVersion, currentSignature: reader.sourceSignature)
        let fromData = try DraftPack.decodeDraftPack(
            Data(old.utf8), currentRelease: reader.dictionaryVersion, currentSignature: reader.sourceSignature)
        for result in [fromFile, fromData] {
            guard case .ready(let pack) = result else { return XCTFail() }
            let session = try CodingSession(draft: pack, reader: reader)
            try await session.suggestBatch()
            let rows = await session.summaries(scope: .all)
            XCTAssertEqual(Set(rows.map(\.domain)), [.sh, .pr])
            XCTAssertTrue(rows.allSatisfy { $0.status == .attention })
            await helper.mustThrow { _ = try await session.acceptExactMatches() }
            await helper.mustThrow { _ = try await session.exportCodedCSV() }
            let accepted = try await session.acceptExactMatches(scope: .all)
            XCTAssertEqual(accepted.acceptedCount, 0)
        }
    }

    func testSingleLanguageAuditAndPrivateMapping() async throws {
        let helper = CodingEngineTests()
        let dir = helper.root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let release = try HierarchySMQTests().fixture(dir)
        let only = try XCTUnwrap(DictionaryDiscovery.scan(roots: [release.directories["zh"]!]).releases.first)
        let index = dir.appending(path: "single.mdx2")
        try Mdx2Builder.build(release: only, destination: index)
        let reader = try Mdx2Reader(url: index)
        let doc = try ListingParser.parse(
            data: Data("SUBJID,AETERM,AELLT,SITEID,姓名\nSECRET,恶心,Nausea,SECRET,SECRET".utf8), filename: "x.csv")
        for i in [0, 3, 4] {
            XCTAssertThrowsError(
                try ListingParser.extract(
                    doc, columnOverrides: [.init(sheetName: "Sheet1", columnIndex: i, codingType: .ae)]))
        }
        let audit = try AuditEngine(document: doc, reader: reader)
        XCTAssertEqual(audit.rows.first?.risk, .p2)
        XCTAssertTrue(audit.rows.first?.findings.contains { $0.reason == "请载入英文词典核对名称" } == true)
        let ids = Set(audit.rows.map(\.id))
        try await audit.apply(ids: ids, lltCode: 10_000_100)
        let store = DecisionStore(file: dir.appending(path: "manual.json"))
        try await audit.saveDecision(id: audit.rows[0].id, to: store, rationale: "核实")
        let result = try await QuickCoding("恶心", reader: reader).run(store: store)
        XCTAssertEqual(result.first?.source, "决策库")
        try await audit.export(to: dir.appending(path: "output"), ids: ids)
        for name in ["queries.csv", "audit_report.csv"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appending(path: "output/" + name).path))
        }
    }

    func testDictionaryChangeInvalidatesSavedCode() async throws {
        let reader = try licensed()
        let helper = CodingEngineTests()
        let dir = helper.root()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = DecisionStore(file: dir.appending(path: "manual.json"))
        let old = try helper.fixture(dir, version: "29.0")
        let entry = try await store.save(domain: .mh, rawTerm: "历史术语", lltCode: 10_000_100, rationale: "核实", reader: old)
        let data = try await store.exportJSON()
        try await store.delete(id: entry.id)
        let obsolete = String(decoding: data, as: UTF8.self).replacingOccurrences(
            of: "\"lltCode\":10000100", with: "\"lltCode\":10042447")
        try await store.importJSON(Data(obsolete.utf8))
        let quick = try QuickCoding("历史术语", domain: .mh, reader: reader)
        let rows = try await quick.run(store: store)
        XCTAssertEqual(rows.first?.status, .attention)
        XCTAssertEqual(rows.first?.risk, .p0)
        let dataOut = try await quick.session.exportCodedCSV()
        XCTAssertFalse(String(decoding: dataOut, as: UTF8.self).contains("10042447"))
    }
}
