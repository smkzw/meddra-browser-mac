import XCTest
@testable import MedDRACore

final class CodingEngineTests: XCTestCase {
    func fixture(_ root: URL, version: String = "29.1", duplicate: Bool = false) throws -> Mdx2Reader {
        let original = try HierarchySMQTests().fixture(root, version: version)
        if duplicate {
            for (language, folder) in original.directories {
                let url = folder.appendingPathComponent("llt.asc")
                let text = try String(contentsOf: url, encoding: .utf8)
                try (text + "10000888$\(language == "en" ? "Nausea" : "恶心")$10000100$$$$$$$Y$$\n").write(to: url, atomically: true, encoding: .utf8)
            }
        }
        let release = try XCTUnwrap(DictionaryDiscovery.scan(roots: [root]).releases.first { $0.version == version })
        let url = root.appendingPathComponent(UUID().uuidString + ".mdx2")
        try Mdx2Builder.build(release: release, destination: url)
        return try Mdx2Reader(url: url)
    }
    func listing(_ csv: String = "不良事件名称,STUDYID,SITEID,USUBJID,VISIT,AESPID,姓名,PHONE\nNausea,S1,C1,P1,V1,1,PRIVATE_NAME,PRIVATE_PHONE\nnausea,S1,C1,P2,V1,2,x,y\nOld,S1,C1,P3,V1,3,x,y\n恶心呕吐,S1,C1,P4,V1,4,x,y\nNausea,S1,C1,P5,V2,5,x,y\n") throws -> ListingExtraction {
        try ListingParser.extract(ListingParser.parse(data: Data(csv.utf8), filename: "Listing.csv"))
    }
    func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    func mustThrow(_ operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do { try await operation(); XCTFail("Expected rejection", file: file, line: line) } catch {}
    }
    func testSuggestionsExactAcceptanceAndReviewValidation() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try fixture(dir), extracted = try listing(), session = try CodingSession(listing: extracted, reader: reader)
        let before = await session.snapshot()
        XCTAssertEqual(before.summary.totalTerms, 4); XCTAssertEqual(before.summary.occurrenceCount, 5)
        XCTAssertEqual(before.summary.pending, 4)
        let noSuggestions = try await session.acceptExactMatches(); XCTAssertEqual(noSuggestions.acceptedCount, 0)
        try await session.suggestBatch(chunkSize: 1)
        let suggested = await session.snapshot()
        XCTAssertEqual(suggested.summary.pending, 4); XCTAssertEqual(suggested.summary.eligibleExact, 1)
        XCTAssertTrue(suggested.items.allSatisfy { $0.suggestion != nil })
        let result = try await session.acceptExactMatches()
        XCTAssertEqual(result.acceptedCount, 1); XCTAssertEqual(result.skipped.count, 3)
        let exact = extracted.terms.first { $0.rawTerm == "Nausea" }!.id
        let lower = extracted.terms.first { $0.rawTerm == "nausea" }!.id
        let old = extracted.terms.first { $0.rawTerm == "Old" }!.id
        let compound = extracted.terms.first { $0.rawTerm == "恶心呕吐" }!.id
        await mustThrow { try await session.applyDecision(termID: old, input: .init(state: .accepted, lltCode: 10000999)) }
        await mustThrow { try await session.applyDecision(termID: lower, input: .init(state: .modified, lltCode: 10000100, ptCode: 10000101)) }
        await mustThrow { try await session.applyDecision(termID: lower, input: .init(state: .modified, lltCode: 99999999)) }
        await mustThrow { try await session.applyDecision(termID: compound, input: .init(state: .accepted, lltCode: 10000100)) }
        await mustThrow { try await session.applyDecision(termID: compound, input: .init(state: .modified, lltCode: 10000100)) }
        try await session.applyDecision(termID: lower, input: .init(state: .modified, lltCode: 10000100, ptCode: 10000100, note: "核实原词"))
        try await session.applyDecision(termID: old, input: .init(state: .rejected, note: "非当前术语"))
        try await session.applyDecision(termID: compound, input: .init(state: .querySplit, note: "请拆分核实"))
        let snapshot = await session.snapshot()
        XCTAssertEqual(snapshot.summary.accepted, 1); XCTAssertEqual(snapshot.summary.modified, 1)
        XCTAssertEqual(snapshot.summary.rejected, 1); XCTAssertEqual(snapshot.summary.querySplit, 1)
        XCTAssertEqual(snapshot.summary.occurrenceCount, 5)
        let again = try await session.acceptExactMatches(); XCTAssertEqual(again.acceptedCount, 0)
        try await session.suggestBatch()
        let retained = await session.snapshot(); XCTAssertEqual(retained.items.map(\.decision), snapshot.items.map(\.decision))
        try await session.applyDecision(termID: exact, input: .init(state: .pending))
        let reset = await session.snapshot(); XCTAssertNil(reset.items.first { $0.term.id == exact }?.decision.lltCode)
        // An explicit manual correction requires a reason and still preserves the source row.
        try await session.applyDecision(termID: compound, input: .init(state: .modified, lltCode: 10000100, note: "经核实本行仅记录恶心，呕吐另行质疑"))
        let corrected = await session.snapshot(); XCTAssertEqual(corrected.summary.occurrenceCount, 5)
    }
    func testDuplicateCurrentLiteralAndDictionaryLocks() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try fixture(dir), extracted = try listing(), session = try CodingSession(listing: extracted, reader: reader)
        try await session.suggestBatch()
        let other = try fixture(dir, version: "29.0")
        await session.updateActiveDictionary(other)
        let locked = await session.status
        XCTAssertEqual(locked, .versionLocked(.versionMismatch(expected: "29.1", actual: "29.0")))
        await mustThrow { _ = try await session.acceptExactMatches() }
        await mustThrow { try await session.applyDecision(termID: extracted.terms[0].id, input: .init(state: .rejected)) }
        await mustThrow { _ = try await session.exportCodedCSV() }
        await mustThrow { _ = try await session.exportExceptionsCSV() }
        await mustThrow { try await session.suggestBatch() }
        _ = try await session.encodeDraftPack() // A locked review can still be saved explicitly.
        await session.updateActiveDictionary(reader)
        let unlocked = await session.status; XCTAssertEqual(unlocked, .ready)
        let duplicate = try fixture(dir, duplicate: true)
        await session.updateActiveDictionary(duplicate)
        let signatureLock = await session.status
        XCTAssertEqual(signatureLock, .versionLocked(.signatureMismatch(expected: reader.sourceSignature, actual: duplicate.sourceSignature)))
        await mustThrow { _ = try await session.acceptExactMatches() }
        let newSession = try CodingSession(listing: extracted, reader: duplicate)
        try await newSession.suggestBatch()
        let result = try await newSession.acceptExactMatches(); XCTAssertEqual(result.acceptedCount, 0)
    }
    func testRealChineseSubstitutionRequiresPhoneticEvidence() async throws {
        guard let path = ProcessInfo.processInfo.environment["MEDDRA_EXISTING_INDEX"] else { throw XCTSkip("Licensed dictionary index not configured") }
        let reader = try Mdx2Reader(url: URL(fileURLWithPath: path))
        let engine = SearchEngine(reader: reader)
        let query = "干眼综合征"
        let session = try CodingSession(listing: listing("AETERM\n干眼综合征\n"), reader: reader)
        try await session.suggestBatch()
        let snapshot = await session.snapshot()
        let batch = try XCTUnwrap(snapshot.items.first?.suggestion)
        for response in [engine.search(query), engine.search("轻度干眼综合征"), batch] {
            XCTAssertFalse(response.hits.contains {
                $0.term.zh == "突眼综合征" || $0.term.parentPT == 10078046 || $0.term.code == 10078046
            })
            XCTAssertTrue(response.hits.contains { $0.term.zh == "干眼" && $0.term.parentPT == 10013774 })
            XCTAssertFalse(response.hits.contains { $0.isEligibleForExactBatchAccept })
        }

        for (raw, unrelated) in [("膝动脉压迫综合征", "肱动脉压迫综合征"), ("肱静脉压迫综合征", "肱动脉压迫综合征"),
                                 ("胸动脉狭窄", "主动脉狭窄")] {
            XCTAssertFalse(engine.search(raw).hits.contains { $0.term.zh == unrelated }, raw)
        }
        let controls: [(String, String, MatchChannel)] = [
            ("突眼综合征", "突眼综合征", .c0), ("轻度寻麻疹", "荨麻疹", .c3), ("寻麻疹", "荨麻疹", .c4),
            ("血小板升高", "血小板计数升高", .c5), ("荨疹麻", "荨麻疹", .c6), ("headachx", "头痛", .c6),
        ]
        for (raw, expected, channel) in controls {
            XCTAssertTrue(engine.search(raw).hits.contains { $0.term.zh == expected && $0.matchChannel == channel }, raw)
        }
    }
    func testRealDictionaryCodingRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["MEDDRA_EXISTING_INDEX"] else { throw XCTSkip("Licensed dictionary index not configured") }
        let reader = try Mdx2Reader(url: URL(fileURLWithPath: path))
        let headache = try CodingSession(listing:listing("AETERM\nHeadache\n"),reader:reader)
        try await headache.suggestBatch()
        let byCode = await headache.itemsPage(filter:.init(text:"10019211"))
        XCTAssertEqual(byCode.items.map(\.rawTerm),["Headache"])
        let extraction = try listing("不良事件名称,USUBJID,AESPID,姓名\nNausea,SYNTHETIC-001,1,PRIVATE_NAME\nnausea,SYNTHETIC-002,2,PRIVATE_NAME\n恶心呕吐,SYNTHETIC-003,3,PRIVATE_NAME\nNausea,SYNTHETIC-004,4,PRIVATE_NAME\n")
        let session = try CodingSession(listing: extraction, reader: reader)
        try await session.suggestBatch(chunkSize: 2)
        let accepted = try await session.acceptExactMatches(); XCTAssertEqual(accepted.acceptedCount, 1)
        let snapshot = await session.snapshot()
        XCTAssertEqual(snapshot.summary.pending, 2); XCTAssertEqual(snapshot.summary.accepted, 1)
        let compound = extraction.terms.first { $0.rawTerm == "恶心呕吐" }!
        try await session.applyDecision(termID: compound.id, input: .init(state: .querySplit))
        let data = try await session.encodeDraftPack()
        guard case .ready(let pack) = try DraftPack.decodeDraftPack(data, currentRelease: reader.dictionaryVersion, currentSignature: reader.sourceSignature) else { return XCTFail() }
        let restored = try CodingSession(draft: pack, reader: reader)
        let coded = try await restored.exportCodedCSV(), exceptions = try await restored.exportExceptionsCSV()
        XCTAssertEqual(try ListingParser.parse(data: coded, filename: "coded.csv").summaries[0].dataRowCount, 2)
        XCTAssertEqual(try ListingParser.parse(data: exceptions, filename: "exceptions.csv").summaries[0].dataRowCount, 2)
        let text = String(decoding: exceptions, as: UTF8.self)
        XCTAssertTrue(text.contains("10028813")); XCTAssertTrue(text.contains("10047700"))
        XCTAssertFalse(text.contains("PRIVATE_NAME"))
    }
    func testCancellationAndProgress() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let session = try CodingSession(listing: listing(), reader: fixture(dir))
        let recorder = ProgressRecorder()
        try await session.suggestBatch(chunkSize: 1, progress: { recorder.record($0.completed) })
        XCTAssertEqual(recorder.values, [0, 1, 2, 3, 4])
        let task = Task { try await session.suggestBatch(chunkSize: 1) }; task.cancel()
        do { try await task.value; XCTFail("Cancellation must propagate") } catch is CancellationError {}
        let snapshot = await session.snapshot(); XCTAssertEqual(snapshot.summary.pending, 4)
    }
    func testDraftRoundTripMismatchPrivacyAndTampering() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try fixture(dir), extracted = try listing(), session = try CodingSession(listing: extracted, reader: reader)
        try await session.suggestBatch(); _ = try await session.acceptExactMatches()
        let before = await session.snapshot(), filesBefore = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        let data = try await session.encodeDraftPack(), text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("PRIVATE_NAME")); XCTAssertFalse(text.contains("PRIVATE_PHONE"))
        XCTAssertFalse(text.contains("姓名")); XCTAssertFalse(text.contains("PHONE"))
        guard case .ready(let pack) = try DraftPack.decodeDraftPack(data, currentRelease: reader.dictionaryVersion, currentSignature: reader.sourceSignature) else { return XCTFail("Expected same identity") }
        let restored = try CodingSession(draft: pack, reader: reader), after = await restored.snapshot()
        XCTAssertEqual(after.items.map(\.term), before.items.map(\.term)); XCTAssertEqual(after.items.map(\.decision), before.items.map(\.decision))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), filesBefore)
        guard case .versionMismatch(let mismatch) = try DraftPack.decodeDraftPack(data, currentRelease: "29.0", currentSignature: reader.sourceSignature) else { return XCTFail("Expected version mismatch") }
        XCTAssertEqual(mismatch.decisionsPreview, pack.decisions); XCTAssertEqual(mismatch.pack.dictionaryVersion, "29.1")
        let otherReader = try fixture(dir, version: "29.0")
        XCTAssertThrowsError(try CodingSession(draft: pack, reader: otherReader))
        let restarted = try CodingSession.restarting(draft: pack, reader: otherReader)
        let fresh = await restarted.snapshot()
        XCTAssertEqual(fresh.dictionary.version, "29.0"); XCTAssertEqual(fresh.summary.pending, pack.terms.count)
        XCTAssertTrue(fresh.items.allSatisfy { $0.suggestion == nil && $0.decision.lltCode == nil })
        guard case .signatureMismatch = try DraftPack.decodeDraftPack(data, currentRelease: "29.1", currentSignature: String(repeating: "a", count: 64)) else { return XCTFail("Expected signature mismatch") }
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        func decode(_ object: [String: Any]) throws -> DraftDecodeResult { try DraftPack.decodeDraftPack(JSONSerialization.data(withJSONObject: object), currentRelease: "29.1", currentSignature: reader.sourceSignature) }
        json["schemaVersion"] = 2; XCTAssertThrowsError(try decode(json)); json["schemaVersion"] = 1
        json["PATNAME"] = "SECRET"; XCTAssertThrowsError(try decode(json)); json.removeValue(forKey: "PATNAME")
        var terms = json["terms"] as! [[String: Any]], occurrences = terms[0]["occurrences"] as! [[String: Any]], meta = occurrences[0]["metadata"] as! [[String: Any]]
        occurrences[0]["metadata"] = Array(meta.dropLast()); terms[0]["occurrences"] = occurrences; json["terms"] = terms
        XCTAssertThrowsError(try decode(json))
        meta[0]["name"] = "changed"; occurrences[0]["metadata"] = meta; terms[0]["occurrences"] = occurrences; json["terms"] = terms
        XCTAssertThrowsError(try decode(json))
        meta[0]["name"] = "PATNAME"; occurrences[0]["metadata"] = meta; terms[0]["occurrences"] = occurrences; json["terms"] = terms
        XCTAssertThrowsError(try decode(json))
        json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        var decisions = json["decisions"] as! [[String: Any]]
        let index = decisions.firstIndex { ($0["state"] as? String) == "accepted" }!
        decisions[index]["ptCode"] = 10000101; json["decisions"] = decisions
        guard case .ready(let forged) = try decode(json) else { return XCTFail() }
        XCTAssertThrowsError(try CodingSession(draft: forged, reader: reader))
        decisions[index]["ptCode"] = 10000100; decisions[index]["primarySOCCode"] = 10000002; json["decisions"] = decisions
        guard case .ready(let forgedSOC) = try decode(json) else { return XCTFail() }
        XCTAssertThrowsError(try CodingSession(draft: forgedSOC, reader: reader))
        XCTAssertThrowsError(try DraftPack.decodeDraftPack(Data(data.dropLast()), currentRelease: "29.1", currentSignature: reader.sourceSignature))
    }
    func testSeparateCSVFormulaNeutralizationAndCompoundReferences() async throws {
        let dir = root(); defer { try? FileManager.default.removeItem(at: dir) }
        let reader = try fixture(dir), extracted = try listing(), session = try CodingSession(listing: extracted, reader: reader)
        try await session.suggestBatch(); _ = try await session.acceptExactMatches()
        let exact = extracted.terms.first { $0.rawTerm == "Nausea" }!.id, compound = extracted.terms.first { $0.rawTerm == "恶心呕吐" }!.id
        try await session.applyDecision(termID: exact, input: .init(state: .accepted, lltCode: 10000100, note: "=SUM(1,2)"))
        try await session.applyDecision(termID: compound, input: .init(state: .querySplit, note: "原行不变"))
        let coded = try await session.exportCodedCSV(), exceptions = try await session.exportExceptionsCSV()
        XCTAssertEqual(Array(coded.prefix(3)), [239,187,191]); XCTAssertEqual(Array(exceptions.prefix(3)), [239,187,191])
        let parsed = try ListingParser.parse(data: coded, filename: "coded.csv")
        XCTAssertEqual(parsed.summaries[0].dataRowCount, 3)
        let columns = parsed.summaries[0].columns
        let note = try XCTUnwrap(columns.first { $0.name == "备注" }?.index)
        XCTAssertEqual(parsed.sheets[0].rows.filter { $0.cells[note] == "'=SUM(1,2)" }.count,2)
        XCTAssertNotNil(columns.first { $0.name == "词典版本" }); XCTAssertNotNil(columns.first { $0.name == "索引签名" })
        let exceptionDocument = try ListingParser.parse(data: exceptions, filename: "exceptions.csv")
        XCTAssertEqual(exceptionDocument.summaries[0].dataRowCount, 2)
        let reference = try XCTUnwrap(exceptionDocument.summaries[0].columns.first { $0.name == "拆分建议参考" }?.index)
        let value = exceptionDocument.sheets[0].rows.compactMap { $0.cells[reference] }.joined()
        XCTAssertTrue(value.contains("10000100")); XCTAssertTrue(value.contains("10000101")); XCTAssertTrue(value.contains("各类检查"))
        for data in [coded, exceptions] { let text = String(decoding: data, as: UTF8.self); XCTAssertFalse(text.contains("PRIVATE_NAME")); XCTAssertFalse(text.contains("PRIVATE_PHONE")) }
        for prefix in ["=", "+", "-", "@", "\t", "\r", "  =", " \t", "\n@", "\u{00a0}+"] { XCTAssertTrue(CSVExporter.neutralized(prefix + "1").hasPrefix("'"), prefix) }
        XCTAssertEqual(CSVExporter.neutralized("正常文本"), "正常文本")
        XCTAssertEqual(CSVExporter.neutralized("  normal"), "  normal")
    }
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = [Int]()
    func record(_ value: Int) { lock.lock(); defer { lock.unlock() }; storage.append(value) }
    var values: [Int] { lock.lock(); defer { lock.unlock() }; return storage }
}
