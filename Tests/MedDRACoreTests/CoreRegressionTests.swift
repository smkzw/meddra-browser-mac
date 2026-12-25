import XCTest
import CryptoKit
@testable import MedDRACore

final class CoreRegressionTests: XCTestCase {
    func testDelimitedReadyAndSingleColumnPreserved() throws {
        for ext in ["csv","txt","tsv"] {
            let doc = try ListingParser.parse(data:Data("AETERM\r\nMG\r\n恶心;呕吐\r\n头痛;头晕\r\n".utf8),filename:"terms."+ext)
            let sheet = try XCTUnwrap(doc.summaries.first)
            XCTAssertTrue(sheet.headersVerified && sheet.rowCountIsComplete)
            XCTAssertEqual(sheet.columns.count,1)
            XCTAssertEqual(sheet.dataRowCount,3)
            let terms = try ListingParser.extract(doc).terms
            XCTAssertEqual(terms.map(\.rawTerm),["MG","恶心;呕吐","头痛;头晕"])
            XCTAssertEqual(try ListingParser.extract(ListingParser.prepareSelection(doc,sheetNames:["Sheet1"])).terms,terms)
        }
        let quoted = try ListingParser.parse(data:Data("AETERM;SUBJID\n\"恶心;呕吐,头痛,头晕\";01".utf8),filename:"terms.csv")
        XCTAssertEqual(try ListingParser.extract(quoted).terms.first?.rawTerm,"恶心;呕吐,头痛,头晕")
    }

    func testPrivateHeaderWinsOverOIDAndManualSelections() throws {
        for label in ["姓名","PATNAME","INITIALS","DOB","出生日期","证件","电话","邮箱","地址"] {
            for header in ["事件,\(label)\nAETERM,SUBJID", "事件,\(label)\n症状,编号\nAETERM,MHTERM","事件,受试者编号\nAETERM,PATNAME"] {
                let doc = try ListingParser.parse(data:Data((header+"\n恶心,SECRET\n").utf8),filename:"terms.csv")
                let column = doc.summaries[0].columns[1]
                XCTAssertTrue(column.isSensitive,header)
                XCTAssertEqual(column.role,.privateField)
                XCTAssertEqual(doc.suggestedColumns.map(\.columnIndex),[0])
                XCTAssertTrue(doc.suggestedMetaColumns.isEmpty)
                XCTAssertNil(doc.sheets[0].rows.first?.cells[1])
                let target = ColumnOverride(sheetName:"Sheet1",columnIndex:1,codingType:.mh)
                XCTAssertThrowsError(try ListingParser.extract(doc,columnOverrides:[target]))
                XCTAssertThrowsError(try ListingParser.extract(doc,selectedMetaColumns:[target.reference]))
            }
        }
    }

    func testProvenanceOIDRowDoesNotPromoteUnrecognizedField() throws {
        let csv="疾病名称,姓名\nVENDOR_FIELD,SUBJID\n头痛,SECRET\n"
        let doc=try ListingParser.parse(data:Data(csv.utf8),filename:"terms.csv")
        XCTAssertTrue(doc.suggestedColumns.isEmpty)
        XCTAssertTrue(doc.suggestedMetaColumns.isEmpty)
        XCTAssertEqual(doc.summaries[0].columns[1].role,.privateField)
        let selected=ColumnOverride(sheetName:"Sheet1",columnIndex:0,codingType:.mh)
        XCTAssertEqual(try ListingParser.extract(doc,columnOverrides:[selected]).terms.first?.rawTerm,"头痛")
    }

    func testMissingFormulaCacheAndOversizeCoordinate() throws {
        func document(_ cell:String) throws -> ListingDocument {
            let header = XLSXFixture.inline("A1","AETERM")+XLSXFixture.inline("B1","OTHER")
            let sheet = XLSXFixture.sheet("<row r=\"1\">"+header+"</row><row r=\"2\">"+cell+"</row>")
            return try XLSXParser.parse(data:XLSXFixture.zip(XLSXFixture.files(sheets:[("AE",sheet)])))
        }
        for cache in ["","<v/>"] {
            let doc = try document("<c r=\"A2\"><f>B2</f>\(cache)</c>")
            XCTAssertThrowsError(try ListingParser.extract(doc)) { error in
                guard case ListingError.invalidFile(let message) = error else { return XCTFail() }
                for fragment in ["AE","A2","Excel","保存"] { XCTAssertTrue(message.contains(fragment)) }
            }
        }
        let doc = try document("<c r=\"A2\" t=\"str\"><f>B2</f><v>恶心</v></c><c r=\"B2\"><f>1</f></c>")
        XCTAssertEqual(try ListingParser.extract(doc).terms.first?.rawTerm,"恶心")
        XCTAssertThrowsError(try document("<c r=\""+String(repeating:"Z",count:100)+"2\"><v>1</v></c>")) {
            guard case ListingError.invalidFile = $0 else { return XCTFail() }
        }
    }

    func testCompoundBoundariesAndSingleCodeGuard() async throws {
        for query in ["血氧饱和度下降","饱和度下降","中和抗体","ALT/SGPT","AST/ALT 比值升高","血压120/80","恶心+=1","头痛;80"] {
            XCTAssertTrue(ClinicalLinguistics.compoundSegments(query).isEmpty,query)
        }
        for sep in [";","；","/","伴有","伴随","合并","以及","并且"] {
            XCTAssertEqual(ClinicalLinguistics.compoundSegments("恶心"+sep+"呕吐"),["恶心","呕吐"])
        }
        let helper=CodingEngineTests(), root=helper.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let reader=try helper.fixture(root), listing=try helper.listing("AETERM\n恶心;呕吐\n")
        XCTAssertNotNil(SearchEngine(reader:reader).search("恶心;呕吐").compoundAlert)
        let session=try CodingSession(listing:listing,reader:reader)
        await helper.mustThrow { try await session.applyDecision(termID:listing.terms[0].id,input:.init(state:.accepted,lltCode:10000100)) }
    }

    func testBatchGuardPageFilterAndManifest() async throws {
        let helper=CodingEngineTests(), root=helper.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let reader=try helper.fixture(root), listing=try helper.listing("PRTRT\nNausea\nNausea\nUnknown\n")
        let session=try CodingSession(listing:listing,reader:reader)
        let id=listing.terms[0].id
        await helper.mustThrow { try await session.applyBatchDecision(termIDs:[id],input:.init(state:.accepted,lltCode:10000100)) }
        let before=await session.itemsPage(filter:.init(text:"10000100"))
        XCTAssertEqual(before.total,0)
        try await session.suggestBatch()
        let suggested=await session.itemsPage(filter:.init(text:"10000100"))
        XCTAssertTrue(suggested.items.contains { $0.id==id })
        try await session.applyDecision(termID:id,input:.init(state:.modified,lltCode:10000101))
        for text in ["10000100","恶心","10000101","vomiting","呕吐"] {
            for sort in [CodingSort.source,.rawTerm] {
                let page=await session.itemsPage(filter:.init(state:.modified,text:text),sort:sort)
                XCTAssertEqual(page.items.map(\.id),[id],text)
            }
        }
        let bundle=try await session.exportBundle(to:root.appendingPathComponent("bundle"))
        let manifest=try XCTUnwrap(JSONSerialization.jsonObject(with:Data(contentsOf:bundle.manifest)) as? [String:Any])
        XCTAssertEqual(manifest["sourceSignature"] as? String,reader.sourceSignature)
        XCTAssertEqual(manifest["codedRowCount"] as? Int,2)
        XCTAssertEqual(manifest["exceptionRowCount"] as? Int,1)
        for (url,key) in [(bundle.codedCSV,"codedCSVSHA256"),(bundle.exceptionsCSV,"exceptionsCSVSHA256")] {
            let bytes=try Data(contentsOf:url)
            XCTAssertTrue(String(decoding:bytes,as:UTF8.self).contains("\"PR\""))
            XCTAssertEqual(manifest[key] as? String,SHA256.hash(data:bytes).map { String(format:"%02x",$0) }.joined())
        }
    }
}

extension CoreRegressionTests {
    func testChineseOnlyTrendsCautionsAndExactPT() throws {
        let root=CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try HierarchySMQTests().fixture(root)
        let zh=try XCTUnwrap(source.directories["zh"])
        func append(_ file:String,_ text:String) throws {
            let url=zh.appendingPathComponent(file+".asc")
            try (String(contentsOf:url,encoding:.utf8)+text).write(to:url,atomically:true,encoding:.utf8)
        }
        try append("pt","10000200$发热；咳嗽$\n")
        try append("llt","10000201$血压升高$10000103$$$$$$$Y$$\n10000202$高钾血症$10000103$$$$$$$Y$$\n10000203$白细胞计数降低$10000103$$$$$$$Y$$\n")
        try "血压高$血压升高$1$\n高钾$高钾血症$2$\n".write(to:zh.appendingPathComponent("meddra_synonym_chinese.asc"),atomically:true,encoding:.utf8)
        let release=try XCTUnwrap(DictionaryDiscovery.scan(roots:[zh]).releases.first)
        XCTAssertNil(release.directories["en"])
        let index=root.appendingPathComponent("index.mdx2")
        try Mdx2Builder.build(release:release,destination:index)
        let reader=try Mdx2Reader(url:index), engine=SearchEngine(reader:reader)
        for (query,expected) in [("ALT↑","丙氨酸氨基转移酶升高"),("WBC↓","白细胞计数降低")] {
            XCTAssertEqual(engine.search(query).hits.first?.term.zh,expected)
        }
        for (query,expected) in [("血压高","血压升高"),("高钾","高钾血症")] {
            let hit=try XCTUnwrap(engine.search(query).hits.first { $0.term.zh==expected })
            XCTAssertEqual(hit.matchChannel,.c2)
            XCTAssertEqual(hit.clinicalWarning?.type,.crossSOC)
            XCTAssertLessThanOrEqual(hit.score,78)
            XCTAssertFalse(hit.isEligibleForExactBatchAccept)
        }
        let listing=try CodingEngineTests().listing("AETERM\n发热；咳嗽\n")
        XCTAssertNil(engine.search("发热；咳嗽").compoundAlert)
        XCTAssertFalse(CodingSession.hasCompound(listing.terms[0],reader:reader))
    }

    func testInactiveChildGroupFiltersAllMembershipViews() throws {
        let root=CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try HierarchySMQTests().fixture(root)
        for folder in source.directories.values {
            let url=folder.appendingPathComponent("smq_list.asc")
            let text=try String(contentsOf:url,encoding:.utf8).replacingOccurrences(of:"29.1$A$N$",with:"29.1$I$N$")
            try text.write(to:url,atomically:true,encoding:.utf8)
        }
        let release=try XCTUnwrap(DictionaryDiscovery.scan(roots:[root]).releases.first)
        let index=root.appendingPathComponent("index.mdx2")
        try Mdx2Builder.build(release:release,destination:index)
        let reader=try Mdx2Reader(url:index)
        XCTAssertFalse(reader.smqMembers(code:20000001).items.contains { $0.termCode==20000003 })
        XCTAssertTrue(reader.smqMembers(code:20000001,includeNonCurrent:true).items.contains { $0.termCode==20000003 })
        for level in [TermLevel.llt,.pt] {
            let term=try XCTUnwrap(reader.term(code:10000110,level:level))
            XCTAssertTrue(reader.smqs(containing:term).isEmpty)
            XCTAssertTrue(reader.smqMembershipSummaries(for:term).isEmpty)
            XCTAssertEqual(reader.smqs(containing:term,includeNonCurrent:true).map(\.code),[20000001,20000003])
            XCTAssertEqual(reader.smqMembershipSummaries(for:term,includeNonCurrent:true).count,2)
        }
    }

    func testBrokenSiblingAndDuplicateSOCOrder() throws {
        let root=CodingEngineTests().root()
        defer { try? FileManager.default.removeItem(at:root) }
        let source=try HierarchySMQTests().fixture(root)
        let bad=root.appendingPathComponent("MedDRA_29_0_English")
        try FileManager.default.createDirectory(at:bad,withIntermediateDirectories:true)
        try Data([0xff,0xff]).write(to:bad.appendingPathComponent("soc.asc"))
        try Data().write(to:bad.appendingPathComponent("llt.asc"))
        let english=try XCTUnwrap(source.directories["en"])
        try "1$10022891$\n2$10022891$\n".write(to:english.appendingPathComponent("intl_ord.asc"),atomically:true,encoding:.utf8)
        let result=try DictionaryDiscovery.scan(roots:[root])
        XCTAssertEqual(result.releases.map(\.version),["29.1"])
        XCTAssertTrue(result.warnings.contains { $0.contains(bad.lastPathComponent) })
        let release=try XCTUnwrap(result.releases.first)
        XCTAssertThrowsError(try Mdx2Builder.build(release:release,destination:root.appendingPathComponent("bad.mdx2"))) {
            guard case MedDRAError.invalidSource(let reason) = $0 else { return XCTFail() }
            XCTAssertTrue(reason.contains("SOC"))
        }
    }
}
