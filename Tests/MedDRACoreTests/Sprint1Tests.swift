import XCTest
@testable import MedDRACore

final class Sprint1Tests: XCTestCase {
    func testFormat3PagingMembershipAndRanking() throws {
        try HierarchySMQTests().withReader { r in
            let term=try XCTUnwrap(r.term(code:10000100,level:.llt))
            let all=r.paths(for:term),first=r.pathsPage(for:term,limit:1),last=r.pathsPage(for:term,offset:1,limit:1)
            XCTAssertEqual(first.total,2);XCTAssertEqual(first.nextOffset,1)
            XCTAssertEqual(first.items+last.items,all);XCTAssertNil(last.nextOffset)
            XCTAssertTrue(r.pathsPage(for:term,offset:Int.max).items.isEmpty)
            XCTAssertEqual(r.pathsPage(for:term,filter:"Gastrointestinal").total,1)
            let parent=try XCTUnwrap(r.term(code:10000020,level:.hlt))
            let child=try XCTUnwrap(r.term(code:10000105,level:.pt))
            let index=try XCTUnwrap(r.indexOfChild(child,under:parent))
            XCTAssertEqual(r.children(of:parent,offset:index,limit:1).items,[child])
            let memberships=r.smqMembershipSummaries(for:term)
            XCTAssertEqual(memberships.count,1);XCTAssertEqual(memberships[0].scope,2);XCTAssertEqual(memberships[0].category,"A")
            XCTAssertEqual(r.searchSMQRanked("Test").first?.matchSource,.name)
            XCTAssertEqual(r.searchSMQRanked("Nausea").first?.matchSource,.member)
            XCTAssertEqual(r.searchSMQRanked("description nausea").first?.matchSource,.description)
            XCTAssertEqual(Mdx2Format.version,3)
        }
    }
    func testVendorHeadersUTF16SemicolonAndPrivacy() throws {
        for header in ["不良事件名称(AETERM)","AE Term [AETERM]","AETERM"] {
            let csv="Research information\n\(header);DOB;LLTTERM\nNausea;PRIVACY_SENTINEL;ignored\n"
            let document=try ListingParser.parse(data:try XCTUnwrap(csv.data(using:.utf16)),filename:"input.csv")
            XCTAssertEqual(document.suggestedColumns.count,1)
            let result=try ListingParser.extract(document)
            XCTAssertEqual(result.terms.map(\.rawTerm),["Nausea"])
            XCTAssertEqual(result.terms.first?.occurrences.first?.row,3)
            XCTAssertTrue(document.summaries[0].columns[1].isSensitive)
            XCTAssertThrowsError(try ListingParser.extract(document,selectedMetaColumns:[ColumnReference(sheetName:"Sheet1",columnIndex:1)]))
        }
        XCTAssertTrue(ListingParser.isCodingReference("AE_LLT"))
        let triple="Study\n不良事件名称\nAETERM\n单位提示\nNausea\n"
        let doc=try ListingParser.parse(data:Data(triple.utf8),filename:"x.csv")
        XCTAssertEqual(doc.summaries[0].headerRows,[2,3,4])
        XCTAssertEqual(try ListingParser.extract(doc).terms.map(\.rawTerm),["Nausea"])
    }
    func testRevisionPagingBatchAndAtomicBundle() async throws {
        let root=URL(fileURLWithPath:"/tmp").appendingPathComponent("meddra-synthetic-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let helper=CodingEngineTests(),reader=try helper.fixture(root),listing=try helper.listing()
        let session=try CodingSession(listing:listing,reader:reader)
        try await session.suggestBatch()
        let first=await session.itemsPage(limit:2)
        XCTAssertEqual(first.total,4);XCTAssertEqual(first.items.count,2)
        let occurrence=await session.occurrencesPage(termID:listing.terms[0].id,offset:1,limit:1)
        XCTAssertEqual(occurrence.total,2);XCTAssertEqual(occurrence.items.count,1)
        try await session.applyBatchDecision(termIDs:[listing.terms[0].id,listing.terms[1].id],input:DecisionInput(state:.rejected))
        let saved=await session.editRevision
        try await session.applyDecision(termID:listing.terms[2].id,input:DecisionInput(state:.querySplit))
        await session.markSaved(revision:saved)
        let dirty=await session.isDirty;XCTAssertTrue(dirty)
        let summary=await session.summary;XCTAssertEqual(summary.rejected,2);XCTAssertEqual(summary.querySplit,1)
        let bundle=try await session.exportBundle(to:root.appendingPathComponent("bundle"))
        XCTAssertEqual(bundle.revision,3)
        let manifest=try JSONSerialization.jsonObject(with:Data(contentsOf:bundle.directory.appendingPathComponent("manifest.json"))) as! [String:Any]
        XCTAssertEqual(manifest["revision"] as? Int,3)
        let csv=try String(contentsOf:bundle.directory.appendingPathComponent("exceptions.csv"),encoding:.utf8)
        XCTAssertFalse(csv.contains("PRIVATE_NAME"));XCTAssertFalse(csv.contains("PRIVATE_PHONE"))
        do { _ = try await session.exportBundle(to:bundle.directory);XCTFail("Must not overwrite existing bundle") } catch {}
    }
    func testUnrestrictedDistance() {
        XCTAssertEqual(ClinicalLinguistics.distance("CA","ABC"),2)
        XCTAssertEqual(ClinicalLinguistics.distance("a cat","an act"),2)
    }
}

extension Sprint1Tests {
    func testSelectedMergePreparationAndLatePrivacy() throws {
        let header="<row r=\"1\">"+XLSXFixture.inline("A1","Clinical fields")+"</row><row r=\"2\">"+XLSXFixture.inline("A2","AETERM")+XLSXFixture.inline("B2","MHTERM")+"</row>"
        let body=(3...60).map { "<row r=\"\($0)\">"+XLSXFixture.inline("A\($0)","Nausea")+XLSXFixture.inline("B\($0)","Vomiting")+"</row>" }.joined()
        let xml=XLSXFixture.sheet(header+body).replacingOccurrences(of:"</worksheet>",with:"<mergeCells count=\"1\"><mergeCell ref=\"A1:B1\"/></mergeCells></worksheet>")
        let bytes=try XLSXFixture.zip(XLSXFixture.files(sheets:[("AE",xml)]),deflated:true)
        let preview=try ListingParser.parse(data:bytes,filename:"listing.xlsx")
        XCTAssertFalse(preview.summaries[0].headersVerified)
        let selected=try ListingParser.prepareSelection(preview,sheetNames:["AE"])
        XCTAssertTrue(selected.summaries[0].headersVerified)
        XCTAssertTrue(selected.summaries[0].columns[1].name.contains("Clinical fields"))
        XCTAssertEqual(try ListingParser.extract(selected).occurrenceCount,116)
        let privateXML=xml.replacingOccurrences(of:"Clinical fields",with:"出生日期")
        let privateDoc=try ListingParser.parse(data:XLSXFixture.zip(XLSXFixture.files(sheets:[("AE",privateXML)])),filename:"p.xlsx")
        XCTAssertThrowsError(try ListingParser.extract(privateDoc,columnOverrides:[ColumnOverride(sheetName:"AE",columnIndex:1,codingType:.mh)]))
    }
    func testPreviewSkipsLargeIrrelevantSheetAndSelectedCRC() throws {
        let header="<row r=\"1\">"+XLSXFixture.inline("A1","AETERM")+"</row>"
        let business=XLSXFixture.sheet(header+"<row r=\"2\">"+XLSXFixture.inline("A2","Nausea")+"</row>")
        let labHeader = "<row r=\"1\">" + XLSXFixture.inline("A1","SUBJID") + "</row>"
        let noise=labHeader + (2...2000).map { "<row r=\"\($0)\">"+XLSXFixture.inline("A\($0)",String(repeating:"x",count:1000))+"</row>" }.joined()
        let data=try XLSXFixture.zip(XLSXFixture.files(sheets:[("AE",business),("LAB",XLSXFixture.sheet(noise))]),deflated:true)
        let document=try ListingParser.parse(data:data,filename:"x.xlsx",limits:ImportLimits(maxUncompressedBytes:300_000))
        XCTAssertEqual(document.summaries.count,2)
        XCTAssertEqual(try ListingParser.extract(document).occurrenceCount,1)
        let stale = [ColumnReference(sheetName: "LAB", columnIndex: 0)]
        XCTAssertTrue(document.suggestedMetaColumns.isEmpty)
        XCTAssertTrue(try ListingParser.extract(document, selectedMetaColumns: stale).selectedMetaColumns.isEmpty)
        XCTAssertThrowsError(try ListingParser.extract(document,columnOverrides:[ColumnOverride(sheetName:"LAB",columnIndex:0,codingType:.other)]))
    }
    func testDateSystemsAndExplicitErrors() throws {
        for system1904 in [false,true] {
            let body="<row r=\"1\">"+XLSXFixture.inline("A1","AETERM")+XLSXFixture.inline("B1","AESTDAT")+"</row><row r=\"2\">"+XLSXFixture.inline("A2","Nausea")+"<c r=\"B2\" s=\"1\"><v>1</v></c></row>"
            var files=XLSXFixture.files(sheets:[("AE",XLSXFixture.sheet(body))])
            files=files.map { name,data in
                var text=String(decoding:data,as:UTF8.self)
                if name=="xl/_rels/workbook.xml.rels" { text=text.replacingOccurrences(of:"</Relationships>",with:"<Relationship Id=\"style\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/></Relationships>") }
                if system1904 && name=="xl/workbook.xml" { text=text.replacingOccurrences(of:"<sheets>",with:"<workbookPr date1904=\"1\"/><sheets>") }
                return (name,Data(text.utf8))
            }
            files.append(("xl/styles.xml",Data("<styleSheet><cellXfs count=\"2\"><xf numFmtId=\"0\"/><xf numFmtId=\"14\"/></cellXfs></styleSheet>".utf8)))
            let listing=try ListingParser.extract(ListingParser.parse(data:XLSXFixture.zip(files),filename:"date.xlsx"))
            XCTAssertEqual(listing.terms[0].occurrences[0].metadata[0].value,system1904 ? "1904-01-02T00:00:00Z":"1900-01-01T00:00:00Z")
        }
        let error=XLSXFixture.sheet("<row r=\"1\">"+XLSXFixture.inline("A1","AETERM")+"</row><row r=\"2\"><c r=\"A2\" t=\"e\"><v>#N/A</v></c></row>")
        let doc=try ListingParser.parse(data:XLSXFixture.zip(XLSXFixture.files(sheets:[("AE",error)])),filename:"error.xlsx")
        XCTAssertThrowsError(try ListingParser.extract(doc))
    }
    func testStreamingDraftRoundtripAndMalformedFields() async throws {
        let root=URL(fileURLWithPath:"/tmp").appendingPathComponent("meddra-draft-test-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let helper=CodingEngineTests(),reader=try helper.fixture(root),session=try CodingSession(listing:helper.listing(),reader:reader)
        let url=root.appendingPathComponent("draft.json")
        _ = try await session.saveDraftPack(to:url)
        guard case .ready(let pack)=try await DraftPack.decodeDraftPack(url:url,currentRelease:reader.dictionaryVersion,currentSignature:reader.sourceSignature) else { return XCTFail("Expected roundtrip") }
        XCTAssertEqual(pack.terms.count,4)
        let data=try Data(contentsOf:url)
        var duplicate=Data("{\"schemaVersion\":1,".utf8);duplicate.append(data.dropFirst())
        XCTAssertThrowsError(try DraftPack.readStream(duplicate,currentRelease:reader.dictionaryVersion,currentSignature:reader.sourceSignature))
        XCTAssertThrowsError(try DraftPack.readStream(data+Data("trailing".utf8),currentRelease:reader.dictionaryVersion,currentSignature:reader.sourceSignature))
        let tooLarge=root.appendingPathComponent("oversize.json")
        FileManager.default.createFile(atPath:tooLarge.path,contents:nil)
        let h=try FileHandle(forWritingTo:tooLarge);try h.truncate(atOffset:UInt64(DraftPack.maximumBytes+1));try h.close()
        do { _ = try await DraftPack.decodeDraftPack(url:tooLarge,currentRelease:reader.dictionaryVersion,currentSignature:reader.sourceSignature);XCTFail("Oversize") } catch {}
    }
    func test256SheetDraftAndMapping() async throws {
        let root=URL(fileURLWithPath:"/tmp").appendingPathComponent("meddra-many-test-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let header="<row r=\"1\">"+XLSXFixture.inline("A1","AETERM")+"</row><row r=\"2\">"+XLSXFixture.inline("A2","Nausea")+"</row>"
        let data=try XLSXFixture.zip(XLSXFixture.files(sheets:(0..<256).map { ("S\($0)",XLSXFixture.sheet(header)) }),deflated:true)
        let extracted=try ListingParser.extract(ListingParser.parse(data:data,filename:"many.xlsx"))
        let reader=try CodingEngineTests().fixture(root),session=try CodingSession(listing:extracted,reader:reader)
        XCTAssertEqual(extracted.occurrenceCount,256)
        let draft=try await session.encodeDraftPack()
        guard case .ready(let pack)=try DraftPack.decodeDraftPack(draft,currentRelease:reader.dictionaryVersion,currentSignature:reader.sourceSignature) else { return XCTFail("256 sheet roundtrip") }
        XCTAssertEqual(pack.columnOverrides.count,256)
    }
    func testSMQInactiveIntermediateDoesNotPropagate() throws {
        let root=URL(fileURLWithPath:"/tmp").appendingPathComponent("meddra-smq-test-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let original=try HierarchySMQTests().fixture(root)
        for folder in original.directories.values {
            let url=folder.appendingPathComponent("smq_content.asc")
            var text=try String(contentsOf:url,encoding:.utf8)
            text=text.replacingOccurrences(of:"20000003$10000110$4$2$A$0$A$",with:"20000003$10000110$4$2$A$0$I$")
            try text.write(to:url,atomically:true,encoding:.utf8)
        }
        let release=try XCTUnwrap(DictionaryDiscovery.scan(roots:[root]).releases.first),index=root.appendingPathComponent("index.mdx2")
        try Mdx2Builder.build(release:release,destination:index)
        let reader=try Mdx2Reader(url:index),term=try XCTUnwrap(reader.term(code:10000110,level:.llt))
        XCTAssertTrue(reader.smqMembershipSummaries(for:term).isEmpty)
        XCTAssertEqual(reader.smqMembershipSummaries(for:term,includeNonCurrent:true).count,2)
    }
}

private final class BuildLatch: @unchecked Sendable {
    let started=DispatchSemaphore(value:0),resume=DispatchSemaphore(value:0),lock=NSLock()
    var calls=0
    func waitUntilStarted()->Bool { started.wait(timeout:.now()+10) == .success }
    func progress() {
        lock.lock();calls += 1;let first=calls==1;lock.unlock()
        if first { started.signal();_ = resume.wait(timeout:.now()+10) }
    }
}
extension Sprint1Tests {
    func testLibrarySingleFlightAndClearEpoch() async throws {
        let root=URL(fileURLWithPath:"/tmp").appendingPathComponent("meddra-flight-test-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let release=try HierarchySMQTests().fixture(root),library=MedDRALibrary(cacheDirectory:root.appendingPathComponent("cache")),latch=BuildLatch()
        let first=Task { try await library.release(release,progress:{ _ in latch.progress() }) }
        let started=await Task.detached { latch.waitUntilStarted() }.value
        XCTAssertTrue(started)
        await library.clearMemoryCache()
        let second=Task { try await library.release(release) }
        // Give the second actor call a chance to join while the first builder is suspended.
        for _ in 0..<20 { await Task.yield() }
        latch.resume.signal()
        let a=try await first.value,b=try await second.value
        XCTAssertTrue(a===b)
        let cached=await library.cachedVersions;XCTAssertTrue(cached.isEmpty)
    }
    func testUTF16BothByteOrdersAndExplicitRoles() throws {
        for encoding in [String.Encoding.utf16LittleEndian,.utf16BigEndian] {
            let bytes=try XCTUnwrap("AETERM;DOB\nNausea;SENTINEL\n".data(using:encoding))
            let doc=try ListingParser.parse(data:bytes,filename:"input.csv")
            XCTAssertEqual(try ListingParser.extract(doc).terms.map(\.rawTerm),["Nausea"])
            XCTAssertTrue(doc.summaries[0].columns[1].isSensitive)
        }
        let names=["AETERM","MHTERM","SHTERM","PRTRT","MHARSN","CMTERM","MHATRT","SHREAS","MHPADESC","LLTTERM","PTCODE","AE_SOC","MDRAVER"]
        let doc=try ListingParser.parse(data:Data((names.joined(separator:",")+"\n").utf8),filename:"roles.csv")
        XCTAssertEqual(doc.suggestedColumns.count,5)
        XCTAssertTrue(doc.summaries[0].columns[5...8].allSatisfy { $0.role == .requiresExplicitSelection })
        XCTAssertTrue(doc.summaries[0].columns[9...12].allSatisfy { $0.role == .existingCoding })
    }
}
extension Sprint1Tests {
    func testOIDHeaderWinsOverRepeatedClinicalWordsInData() throws {
        let csv="AETERM,FLAG1,FLAG2,FLAG3\nNausea,不良事件,不良事件,不良事件\n"
        let doc=try ListingParser.parse(data:Data(csv.utf8),filename:"header.csv")
        XCTAssertEqual(doc.summaries[0].headerRows,[1])
        XCTAssertEqual(try ListingParser.extract(doc).terms.map(\.rawTerm),["Nausea"])
    }
}

extension Sprint1Tests {
    func testNumberedDomainOIDsRemainGenericAndExcludeCodingColumns() throws {
        let csv="MH1TERM,PR2TERM,PR99TRT,AE3TERM,PR2TERM_LLT,治疗措施(VENDOR_FIELD)\nNausea,Vomiting,Nausea,Vomiting,existing,Nausea\n"
        let doc=try ListingParser.parse(data:Data(csv.utf8),filename:"numbered.csv")
        XCTAssertEqual(doc.suggestedColumns.map(\.columnIndex),[0,1,2,3,5])
        XCTAssertEqual(try ListingParser.extract(doc).occurrenceCount,5)
    }
}
