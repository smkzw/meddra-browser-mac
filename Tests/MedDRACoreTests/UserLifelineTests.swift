import XCTest
import AppKit
import CryptoKit
@testable import MedDRACore
@testable import MedDRAApp

@MainActor
final class UserLifelineTests: XCTestCase {
    private func start() throws -> (AppState, URL) {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MEDDRA_BENCHMARK_ROOT"], let base = env["MEDDRA_BENCHMARK_CACHE"] else {
            throw XCTSkip("需要配置本地双版本授权词典及私有缓存目录")
        }
        let cache = URL(fileURLWithPath: base)
        let dir = cache.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        let app = AppState(prefsStore: PreferencesStore(ephemeral: true), cache: cache.appendingPathComponent("lifelines"))
        app.activeTab = .coding
        app.releases = try DictionaryDiscovery.scan(roots: [URL(fileURLWithPath: path)]).releases
        return (app, dir)
    }

    private func activate(_ app: AppState, _ version: String = "29.1") async throws {
        app.selectRelease(try XCTUnwrap(app.releases.first { $0.version == version && $0.isBilingual }))
        await app.buildTask?.value
        XCTAssertEqual(app.activeReader?.dictionaryVersion, version, app.buildError ?? "")
    }

    private func csv(_ text: String, _ dir: URL, _ name: String = "current.csv") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testListingMappingCSVAndXLSX() async throws {
        let (app, dir) = try start()
        try await activate(app)
        let rows = [["Subject ID","AETERM","AESTDTC","AESER","AESEV","SUBJINIT"],
                    ["S1","头痛","2026-01-01","N","1","PRIVATE"], ["S2","头痛","2026-01-02","Y","3","PRIVATE"]]
        func sheet(_ values: [[String]]) -> String {
            var content = ""
            for (i, row) in values.enumerated() {
                content += "<row r=\"\(i+1)\">"
                for (j, cell) in row.enumerated() { content += XLSXFixture.inline(String(UnicodeScalar(65+j)!) + String(i+1), cell) }
                content += "</row>"
            }
            return XLSXFixture.sheet(content)
        }
        let book = dir.appendingPathComponent("mapping.xlsx")
        try XLSXFixture.zip(XLSXFixture.files(sheets: [
            ("目录",sheet([["表单名称","代码"],["不良事件","AETERM"]])), ("AE",sheet(rows))])).write(to: book)
        let flat = try csv(rows.map { $0.joined(separator: ",") }.joined(separator: "\n"), dir)
        for url in [flat, book] {
            await app.importListing(url: url, openMapperIfNeeded: true)
            XCTAssertTrue(app.coding.showColumnMapper)
            let preview = try XCTUnwrap(app.coding.document)
            XCTAssertEqual(preview.suggestedColumns.count, 1)
            let name = url == flat ? "Sheet1" : "AE"
            XCTAssertEqual(preview.suggestedColumns.first?.sheetName, name)
            let result = await app.prepareSelectedSheets([name])
            let doc = try XCTUnwrap(result)
            XCTAssertTrue(doc.summaries.first { $0.name == name }?.headersVerified == true)
            await app.applyColumnMapping(overrides: doc.suggestedColumns, metaColumns: [.init(sheetName: name, columnIndex: 5)])
            XCTAssertTrue(app.coding.diagnosticBanner?.detail.contains("隐私") == true)
            XCTAssertTrue(app.coding.showColumnMapper)
            await app.applyColumnMapping(overrides: doc.suggestedColumns, metaColumns: doc.suggestedMetaColumns)
            await app.runBatchSuggestions()
            XCTAssertEqual(app.coding.summary?.totalTerms, 1)
            let model = try XCTUnwrap(app.coding.selectedModel)
            XCTAssertEqual(model.occurrenceCount, 2)
            XCTAssertNotNil(model.displayLLT)
            let session = try XCTUnwrap(app.coding.session)
            let page = await session.occurrencesPage(termID: model.id)
            XCTAssertEqual(page.items.last?.clinicalFields, ["SUBJID":"S2","START_DATE":"2026-01-02","SERIOUS":"Y","SEVERITY":"3"])
        }
    }
}

extension UserLifelineTests {
    private func row(_ app: AppState, _ text: String) throws -> CodingRowDisplayModel {
        try XCTUnwrap(app.coding.allCachedModels().first { $0.rawTerm == text }, text)
    }

    func testClinicalSuggestionsInspectorAndShortcuts() async throws {
        let (app, dir) = try start()
        try await activate(app)
        let compound = ["恶心呕吐", "ALT/AST升高"], old = ["10000001", "17-羟皮质类固醇升高"]
        let terms = ["头痛","血氧饱和度下降","高钾"] + compound + old
        await app.importListing(url: try csv("AETERM\n" + terms.joined(separator: "\n"), dir))
        await app.runBatchSuggestions()
        XCTAssertEqual(try row(app,"头痛").displayPT?.code, 10019211)
        XCTAssertEqual(try row(app,"血氧饱和度下降").displayLLT?.code, 10033318)
        XCTAssertTrue(try row(app,"高钾").warningTypes.contains(.crossSOC))
        app.openCodingRowInspector(try row(app,"头痛"))
        XCTAssertNotNil(app.inspectorSelection)
        app.coding.tableSearch = "恶心呕吐"
        await app.coding.loadCurrentPage()
        XCTAssertEqual(app.coding.selectedModel?.rawTerm, "恶心呕吐")
        XCTAssertNil(app.inspectorSelection)
        XCTAssertNil(app.coding.inspectorOwnerTermID)
        let changes = NSPasteboard.general.changeCount
        app.copyActiveCode()
        XCTAssertEqual(NSPasteboard.general.changeCount, changes)
        XCTAssertTrue(app.toast?.message.contains("无默认单码") == true)
        app.coding.tableSearch = "10054133"
        await app.coding.loadCurrentPage()
        XCTAssertNil(app.coding.selectedModel)
        XCTAssertEqual(app.coding.allFilteredRowIDs(), [])
        app.coding.clearExtraFilters()
        await app.coding.loadCurrentPage()
        for text in compound + old {
            let model = try row(app,text)
            if compound.contains(text) {
                XCTAssertTrue(model.isCompound)
                XCTAssertNil(model.displayLLT)
                XCTAssertNil(model.displayPT)
                XCTAssertNil(model.displaySOC)
            } else { XCTAssertEqual(model.displayLLT?.current, false) }
            app.coding.selectedTermID = model.id
            app.handleCodingShortcut("A")
            XCTAssertTrue(app.toast?.message.contains(model.isCompound ? "复合事件禁止" : "非当前") == true)
            let applied = await app.applyCodingDecision(termID: model.id, input: .init(state: .modified, lltCode: 10019211, note: "  "))
            XCTAssertFalse(applied)
            XCTAssertEqual(try row(app,text).decision.state, .pending)
        }
        let corrected = await app.applyCodingDecision(termID: try row(app,compound[0]).id,
            input: .init(state: .modified, lltCode: 10028813, note: "另项已单独记录"))
        XCTAssertTrue(corrected)
        XCTAssertEqual(try row(app,compound[0]).displayLLT?.code, 10028813)
    }

    func testSignedCutoffsAcrossRealReleases() async throws {
        let (app, dir) = try start()
        try await activate(app, "29.0")
        let header = "SUBJID,AESPID,AETERM,AESEV\n"
        let data = "S1,1,头痛,1\nS1,2,恶心,1\nS2,3,呕吐,1\nS3,4,历史词甲,1\nS4,5,历史词乙,1\n"
        await app.importListing(url: try csv(header + data + "S5,6,待审,1\nS6,7,拒绝,1\nS7,8,质疑,1", dir, "prior.csv"))
        let decisions: [(String,ReviewState,UInt32?)] = [
            ("头痛",.modified,10019211), ("恶心",.accepted,10028813), ("呕吐",.accepted,10047700),
            ("历史词甲",.accepted,10000398), ("历史词乙",.accepted,10000098), ("拒绝",.rejected,nil), ("质疑",.querySplit,nil)]
        for (text, state, code) in decisions {
            let ok = await app.applyCodingDecision(termID: try row(app,text).id,
                input: .init(state: state, lltCode: code, note: state == .modified ? "已核实原始记录" : ""))
            XCTAssertTrue(ok, text)
        }
        let prior = try XCTUnwrap(app.coding.session)
        let bundle = try await prior.exportBundle(to: dir.appendingPathComponent("R1"))
        let draft = dir.appendingPathComponent("R1.meddra-draft.json")
        _ = try await prior.saveDraftPack(to: draft)
        try await activate(app)
        let next = data.replacingOccurrences(of: "恶心", with: "头晕").replacingOccurrences(of: "呕吐,1", with: "呕吐,3")
        let current = try csv(header + next + "S5,6,待审,1\nS6,7,拒绝,1\nS7,8,质疑,1\nS8,9,发热,1", dir)
        for url in [bundle.codedCSV, draft] {
            await app.importListing(url: current)
            await app.runBatchSuggestions()
            let summary = try await app.compareBaseline(url: url)
            XCTAssertEqual([summary.eligible, summary.added, summary.modifiedVerbatim, summary.dictionaryConflict], [1,4,2,2])
            func diff(_ text: String) throws -> CodingDiff { try XCTUnwrap(app.coding.diffs[row(app,text).id]) }
            XCTAssertEqual(try diff("历史词甲").conflictReason, .nonCurrentLLT)
            XCTAssertEqual(try diff("历史词乙").conflictReason, .parentPTChanged)
            XCTAssertEqual(try diff("历史词乙").previousPTCode, 10000098)
            XCTAssertEqual(try diff("历史词乙").currentPTCode, 10067265)
            XCTAssertEqual(try diff("头晕").previousVerbatim, "恶心")
            XCTAssertEqual(try diff("头晕").changedFields, ["VERBATIM"])
            XCTAssertEqual(try diff("呕吐").changedFields, ["SEVERITY"])
            let valid = try row(app,"头痛").id
            for model in app.coding.pagedRows where model.id != valid {
                do {
                    try await app.applyInheritedDecisions(termIDs: [valid, model.id])
                    XCTFail("禁止混批沿用")
                } catch CodingError.invalidDecision { }
            }
            let count = try await app.applyInheritedDecisions()
            XCTAssertEqual(count, 1)
            let decision = try row(app,"头痛").decision
            XCTAssertTrue(decision.inheritedFromBaseline)
            XCTAssertEqual(decision.baselineDictionaryVersion, "29.0")
            XCTAssertEqual(decision.baselineSourceName, url.lastPathComponent)
            XCTAssertEqual(decision.note, "沿用上轮签核｜已核实原始记录")
            XCTAssertEqual(app.coding.diffSummary?.inherited, 1)
            XCTAssertEqual(app.coding.diffSummary?.eligible, 0)
            app.coding.diffFilter = .changesOnly
            for asc in [true, false] {
                app.coding.sortAscending = asc
                await app.coding.loadCurrentPage()
                XCTAssertEqual(app.coding.totalFilteredRows, 8)
                XCTAssertEqual(Set(app.coding.pagedRows.map(\.id)), Set(app.coding.allFilteredRowIDs()))
                XCTAssertTrue(app.coding.pagedRows.allSatisfy { $0.decision.state == .pending })
            }
        }
    }

    func testVersionLockDraftRestoreAndExternalOpen() async throws {
        let (app, dir) = try start()
        let first = try csv("未知原话\n头痛", dir, "first.csv")
        let second = try csv("AETERM\n头痛\n发热", dir, "second.csv")
        app.enqueueOrOpenExternalURLs([first,second])
        XCTAssertEqual(app.pendingOpenURLs.count, 2)
        try await activate(app)
        for cold in [true, false] {
            if !cold {
                let third = try csv("未知原话\n恶心", dir, "third.csv")
                let last = try csv("AETERM\n呕吐", dir, "last.csv")
                app.enqueueOrOpenExternalURLs([third,last])
            }
            for _ in 0..<300 where app.coding.isImporting { try await Task.sleep(nanoseconds: 10_000_000) }
            XCTAssertTrue(app.coding.showColumnMapper)
            XCTAssertEqual(app.coding.document?.sourceFilename, cold ? "first.csv" : "third.csv")
            XCTAssertTrue(app.toast?.message.contains("其余 1 份未自动覆盖") == true)
            app.coding.cancelColumnMapper()
        }
        await app.importListing(url: second)
        try await app.compareBaseline(url: csv("VERBATIM,LLT_CODE\n头痛,10019211", dir, "old.csv"))
        try await app.applyInheritedDecisions()
        let ok = await app.applyCodingDecision(termID: try row(app,"发热").id, input: .init(state: .querySplit, note: "待核实"))
        XCTAssertTrue(ok)
        let session = try XCTUnwrap(app.coding.session)
        let draft = dir.appendingPathComponent("review.meddra-draft.json")
        _ = try await session.saveDraftPack(to: draft)
        let before = app.coding.pagedRows.map(\.decision)
        XCTAssertTrue(try row(app,"头痛").decision.inheritedFromBaseline)
        try await activate(app, "29.0")
        XCTAssertTrue(app.isCodingLocked)
        do { _ = try await session.exportCodedCSV(); XCTFail() } catch CodingError.versionLocked { }
        do { try await session.applyInheritedDecisions(); XCTFail() } catch CodingError.versionLocked { }
        let blocked = await app.applyCodingDecision(termID: before[0].termID, input: .init(state: .pending))
        XCTAssertFalse(blocked)
        await app.loadDraftPack(url: draft)
        let mismatch = try XCTUnwrap(app.coding.draftMismatch)
        XCTAssertTrue(mismatch.isVersionMismatch)
        let restored = await app.switchBackAndReloadDraft(mismatch)
        XCTAssertTrue(restored)
        XCTAssertFalse(app.isCodingLocked)
        XCTAssertEqual(app.activeIdentity?.version, "29.1")
        XCTAssertNil(app.coding.draftMismatch)
        XCTAssertFalse(app.coding.session === session)
        XCTAssertEqual(app.coding.pagedRows.map(\.decision), before)
    }
}

extension UserLifelineTests {
    // Independently read the fully quoted fixture rows (no embedded CRLF).
    private func readCSV(_ data: Data) throws -> [[String:String]] {
        XCTAssertTrue(data.starts(with: [0xef,0xbb,0xbf]))
        let rows = String(decoding: data.dropFirst(3), as: UTF8.self).components(separatedBy: "\r\n")
            .filter { !$0.isEmpty }.map { line in
                String(line.dropFirst().dropLast()).components(separatedBy: "\",\"").map { $0.replacingOccurrences(of: "\"\"", with: "\"") }
            }
        let header = try XCTUnwrap(rows.first)
        XCTAssertEqual(Set(header).count, header.count)
        return rows.dropFirst().map { values in
            XCTAssertEqual(values.count, header.count)
            return Dictionary(uniqueKeysWithValues: zip(header,values))
        }
    }

    func testAtomicWHODrugExportAndManifest() async throws {
        let (app, dir) = try start()
        try await activate(app)
        let terms = ["头痛","头痛","=HYPERLINK(\"x\")","+CMD","\t=1","恶心呕吐","待审"]
        let header = "USUBJID,AESPID,AETERM,AESTDAT,AEENDTC,AESER,AETOXGR,AEREL,姓名\n"
        let body = terms.enumerated().map { i, text in
            let quoted = "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            return "+S\(i),\(i),\(quoted),2026-01-01,2026-01-02,Y,3,@q,PRIVATE"
        }.joined(separator: "\n")
        await app.importListing(url: try csv(header + body, dir))
        // Both exported occurrences require their own signed source position.
        let baseline = "VERBATIM,LLT_CODE,AESPID,START_DATE,END_DATE,SERIOUS,SEVERITY,RELATIONSHIP\n" +
            ["0","1"].map { "头痛,10019211,\($0),2026-01-01,2026-01-02,Y,3,@q" }.joined(separator: "\n")
        try await app.compareBaseline(url: csv(baseline, dir, "prior.csv"))
        let applied = try await app.applyInheritedDecisions()
        XCTAssertEqual(applied, 1)
        for (i, state) in [(2, ReviewState.accepted),(3,.modified),(4,.rejected),(5,.querySplit)] {
            let ok = await app.applyCodingDecision(termID: try row(app,terms[i]).id,
                input: .init(state: state, lltCode: i < 4 ? 10019211 : nil, note: "=note"))
            XCTAssertTrue(ok)
        }
        let session = try XCTUnwrap(app.coding.session)
        let dest = dir.appendingPathComponent("delivery")
        let bundle = try await session.exportBundle(to: dest)
        let original = try Data(contentsOf: bundle.manifest)
        let manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String:Any])
        let coded = try Data(contentsOf: bundle.codedCSV), exceptions = try Data(contentsOf: bundle.exceptionsCSV)
        for (key, data) in [("codedCSVSHA256",coded),("exceptionsCSVSHA256",exceptions)] {
            XCTAssertEqual(manifest[key] as? String, SHA256.hash(data: data).map { String(format:"%02x",$0) }.joined())
            XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE"))
        }
        let good = try readCSV(coded), other = try readCSV(exceptions)
        XCTAssertEqual(manifest["codedRowCount"] as? Int, 4)
        let ignored = try readCSV(Data(contentsOf:bundle.ignoredCSV))
        XCTAssertEqual(manifest["ignoredRowCount"] as? Int,1)
        XCTAssertEqual(manifest["exceptionRowCount"] as? Int, 2)
        XCTAssertEqual(manifest["occurrences"] as? Int, good.count + other.count + ignored.count)
        XCTAssertEqual((good + other + ignored).compactMap { Int($0["原始行号"] ?? "") }.sorted(), Array(2...8))
        XCTAssertEqual(Set(good.compactMap { $0["AUDIT_PROVENANCE"] }), ["沿用上轮签核","人工接受","人工改码"])
        for record in good {
            for key in ["SUBJID","VERBATIM","LLT_CODE","LLT_NAME","PT_CODE","PT_NAME","SOC_CODE","SOC_NAME",
                        "START_DATE","END_DATE","SERIOUS","SEVERITY","RELATIONSHIP","AESPID","TERM_TYPE"] {
                XCTAssertFalse((record[key] ?? "").isEmpty, key)
            }
            XCTAssertEqual(record["TERM_TYPE"], "AE")
            XCTAssertEqual(record["VERBATIM"], record["原词"])
            XCTAssertEqual(record["LLT_CODE"], record["LLT代码"])
            XCTAssertEqual(record["SUBJID"], "'+S" + (record["AESPID"] ?? ""))
            XCTAssertEqual(record["RELATIONSHIP"], "'@q")
        }
        XCTAssertEqual(good[2]["VERBATIM"], "'" + terms[2])
        XCTAssertEqual(good[3]["VERBATIM"], "'+CMD")
        XCTAssertEqual(ignored[0]["原词"], "'\t=1")
        for record in good + other + ignored {
            for field in record.values {
                XCTAssertFalse(field.trimmingCharacters(in: .whitespacesAndNewlines).first.map { "=+-@".contains($0) } ?? false)
            }
        }
        do { _ = try await session.exportBundle(to: dest); XCTFail("重复目标应拒绝") } catch { }
        XCTAssertEqual(try Data(contentsOf: bundle.manifest), original)
        XCTAssertEqual(try Data(contentsOf: bundle.codedCSV), coded)
        XCTAssertEqual(try Data(contentsOf: bundle.exceptionsCSV), exceptions)
        let roundtrip = try await app.compareBaseline(url: bundle.codedCSV)
        XCTAssertEqual(roundtrip.unchangedInherited, 3)
    }
}

extension UserLifelineTests {
    func testDefaultTargetSheetsAndClearingBothBaselineFormats() async throws {
        let (app, dir) = try start()
        try await activate(app)
        func sheet(_ field: String, _ value: String) -> String {
            let header = XLSXFixture.inline("A1","SUBJID") + XLSXFixture.inline("B1",field) + XLSXFixture.inline("C1","姓名")
            let data = XLSXFixture.inline("A2","S") + XLSXFixture.inline("B2",value) + XLSXFixture.inline("C2","PRIVATE")
            return XLSXFixture.sheet("<row r=\"1\">\(header)</row><row r=\"2\">\(data)</row>")
        }
        let book = dir.appendingPathComponent("book.xlsx")
        try XLSXFixture.zip(XLSXFixture.files(sheets: [
            ("AE",sheet("AETERM","头痛")), ("Lab",sheet("TEST","未选择"))
        ])).write(to: book)
        await app.importListing(url: book, openMapperIfNeeded: true)
        let preview = try XCTUnwrap(app.coding.document)
        let targets = preview.suggestedColumns
        let metas = preview.suggestedMetaColumns
        XCTAssertEqual(metas, [.init(sheetName: "AE", columnIndex: 0)])
        let prepared = await app.prepareSelectedSheets(Set(targets.map(\.sheetName)))
        let doc = try XCTUnwrap(prepared)
        XCTAssertTrue(doc.summaries.last!.columns.contains(where: \.suggestedMetadata))
        let stale = metas + [ColumnReference(sheetName: "Lab", columnIndex: 0)]
        XCTAssertEqual(try ListingParser.extract(doc, columnOverrides: targets, selectedMetaColumns: stale).selectedMetaColumns, metas)
        await app.applyColumnMapping(overrides: targets, metaColumns: metas)
        let previous = try XCTUnwrap(app.coding.session)
        try await previous.applyDecision(termID: row(app,"头痛").id, input: .init(state: .accepted, lltCode: 10019211))
        let coded = dir.appendingPathComponent("signed.csv"), draft = dir.appendingPathComponent("signed.json")
        try await previous.exportCodedCSV().write(to: coded)
        _ = try await previous.saveDraftPack(to: draft)
        await app.importListing(url: book, openMapperIfNeeded: true)
        _ = await app.prepareSelectedSheets(["AE"])
        await app.applyColumnMapping(overrides: targets, metaColumns: metas)
        let session = try XCTUnwrap(app.coding.session)
        XCTAssertFalse(session === previous)
        for url in [coded,draft] {
            XCTAssertFalse(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("PRIVATE"))
            let summary = try await app.compareBaseline(url: url)
            XCTAssertEqual(summary.eligible, 1)
            let cached = await session.itemsPage()
            XCTAssertNotNil(cached.items.first?.diff)
            app.clearBaselineComparison()
            let count = try await app.applyInheritedDecisions()
            XCTAssertEqual(count, 0)
            XCTAssertNil(app.coding.diffSummary)
            XCTAssertTrue(app.coding.diffs.isEmpty)
            let snap = await session.snapshot()
            XCTAssertNil(snap.diffSummary)
            XCTAssertEqual(snap.summary.pending, 1)
            let refreshed = await session.itemsPage()
            XCTAssertNil(refreshed.items.first?.diff)
            do { try await session.applyInheritedDecisions(); XCTFail("已清除的基线不可沿用") }
            catch CodingError.invalidDecision { }
        }
    }
}
