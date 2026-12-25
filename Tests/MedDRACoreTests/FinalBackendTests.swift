import XCTest
@testable import MedDRACore

final class FinalBackendTests: XCTestCase {
    func testDirectoryPreviewAndManualSelection() throws {
        let forms = ["不良事件","生命体征","合并用药","既往病史","体格检查","随机化","筛选期","观察期","退出研究"]
        let rows = [["序号","代码","页面名称","备注"]] + forms.enumerated().map { [String($0.offset),"X",$0.element,""] }
        let csv = rows.map { $0.joined(separator:",") }.joined(separator:"\n")
        let xml = rows.enumerated().map { i, row in
            let cells = zip("ABCD",row).map { XLSXFixture.inline("\($0.0)\(i+1)",$0.1) }.joined()
            return "<row r=\"\(i+1)\">\(cells)</row>"
        }.joined()
        let xlsx = try XLSXFixture.zip(XLSXFixture.files(sheets:[("DOMAIN_NAME",XLSXFixture.sheet(xml))]))
        for (data,name) in [(Data(csv.utf8),"DOMAIN_NAME.csv"),(xlsx,"index.xlsx")] {
            let doc = try ListingParser.parse(data:data,filename:name)
            XCTAssertEqual(doc.summaries[0].headerRows,[1])
            XCTAssertTrue(doc.suggestedColumns.isEmpty)
            let manual = ColumnOverride(sheetName:doc.summaries[0].name,columnIndex:2,codingType:.other)
            XCTAssertEqual(try ListingParser.extract(doc,columnOverrides:[manual]).occurrenceCount,9)
        }
        for csv in ["Sheet Name (Form OID),Form Name\nX,不良事件\n",
                    "字段\n不良事件\nDemographics\nVital Signs\nConcomitant Medications\n",
                    "变量名,变量说明\nAETERM,不良事件\nMHTERM,既往病史\n",
                    "检查(ABC),原因(DEF)\nX,不良事件\n"] {
            let doc = try ListingParser.parse(data:Data(csv.utf8),filename:"x.csv")
            XCTAssertEqual(doc.summaries[0].headerRows,[1])
            XCTAssertTrue(doc.suggestedColumns.isEmpty)
        }
        let data = "MHTERM2,PRTRT2,过敏症状(AHSP),不良事件(VSAENO),过敏史(MHPALYN),不良事件(CMINDC2)\n"
        XCTAssertEqual(try ListingParser.parse(data:Data(data.utf8),filename:"x.csv").suggestedColumns.map(\.columnIndex),[0,1,2])
    }

    func testSensitiveHeadersAndDraftExports() async throws {
        let helper = CodingEngineTests(), root = helper.root()
        defer { try? FileManager.default.removeItem(at:root) }
        let reader = try helper.fixture(root)
        let markers = (1...8).map { "SENTINEL_\($0)" }
        let csv = "AETERM,姓名,生日,出生年月,姓名缩写,电话,身份证号,SUBJINIT,EMAIL\n" +
            ["Nausea","Vomiting"].map { $0 + "," + markers.joined(separator:",") }.joined(separator:"\n")
        let doc = try ListingParser.parse(data:Data(csv.utf8),filename:"x.csv")
        XCTAssertEqual(doc.summaries[0].columns.filter(\.isSensitive).count,8)
        for i in 1...8 {
            XCTAssertThrowsError(try ListingParser.extract(doc,selectedMetaColumns:[.init(sheetName:"Sheet1",columnIndex:i)]))
        }
        let listing = try ListingParser.extract(doc)
        let session = try CodingSession(listing:listing,reader:reader)
        try await session.applyDecision(termID:listing.terms[0].id,input:.init(state:.accepted,lltCode:10000100))
        for data in try await [session.encodeDraftPack(),session.exportCodedCSV(),session.exportExceptionsCSV()] {
            for marker in markers { XCTAssertNil(data.range(of:Data(marker.utf8))) }
        }
        let valid = try CodingSession(listing:helper.listing("AETERM,SUBJID\nNausea,X"),reader:reader)
        let json = String(decoding:try await valid.encodeDraftPack(),as:UTF8.self)
        for name in ["生日","出生年月","SUBJINIT","BIRTHDATE","BRTHDTC","受试者缩写","患者缩写","受试者姓名拼音"] {
            let header = "事件,\(name)\nAETERM,SUBJID\nNausea,X\n"
            XCTAssertTrue(try ListingParser.parse(data:Data(header.utf8),filename:"x.csv").summaries[0].columns[1].isSensitive)
            let tampered = Data(json.replacingOccurrences(of:"SUBJID",with:name).utf8)
            XCTAssertThrowsError(try DraftPack.decodeDraftPack(tampered,currentRelease:reader.dictionaryVersion,currentSignature:reader.sourceSignature))
        }
    }

    func testBoundariesAndOfficialConjunctions() throws {
        for (a,b) in [("下降","降低"),("减低","降低"),("上升","升高"),("增高","升高"),("偏高","升高"),("偏低","降低")] {
            XCTAssertTrue(ClinicalLinguistics.trendVariants("指标"+a+"待复核").contains("指标"+b+"待复核"))
            if !a.hasPrefix("偏") { XCTAssertTrue(ClinicalLinguistics.trendVariants("指标"+b).contains("指标"+a)) }
        }
        XCTAssertTrue(ClinicalLinguistics.compoundSegments("白蛋白/球蛋白比值降低").isEmpty)
        for (host,needle) in [("ast升高","st升高"),("alt2","alt"),("5qt","qt"),("prx","pr")] {
            XCTAssertFalse(SearchEngine.containsTerm(host,needle))
        }
        XCTAssertTrue(SearchEngine.containsTerm("ast/st升高","st"))
        try HierarchySMQTests().withReader { reader in
            let engine = SearchEngine(reader:reader)
            for query in ["NAUSEA AND VOMITING","Nausea and unknownword","恶心和呕吐","恶心并发症"] {
                XCTAssertNil(engine.search(query).compoundAlert)
            }
        }
    }

    func testRealCompoundAndCodingSafety() async throws {
        guard let path = ProcessInfo.processInfo.environment["MEDDRA_EXISTING_INDEX"] else { throw XCTSkip("Licensed dictionary index not configured") }
        let reader = try Mdx2Reader(url:URL(fileURLWithPath:path)), engine = SearchEngine(reader:reader)
        var cases = ["头痛，恶心":["头痛","恶心"], "Headache and nausea":["Headache","nausea"],
                     "Headache & nausea":["Headache","nausea"], "头痛并发热":["头痛","发热"],
                     "头晕伴恶心呕吐":["头晕","恶心","呕吐"], "发热和咳嗽和头痛":["发热","咳嗽","头痛"],
                     "头痛、发热和咳嗽":["头痛","发热","咳嗽"]]
        for sep in ["/","、","及","和"] { cases["ALT"+sep+"AST升高"] = ["ALT升高","AST升高"] }
        let old = ["10000001","17-羟皮质类固醇升高","17- 羟皮质类固醇升高"]
        let queries = cases.keys.sorted() + old + ["血氧饱和度下降","高钾"]
        let helper = CodingEngineTests()
        let listing = try helper.listing("AETERM\n"+queries.joined(separator:"\n"))
        let session = try CodingSession(listing:listing,reader:reader)
        try await session.suggestBatch()
        let snapshot = await session.snapshot()
        XCTAssertEqual(snapshot.summary.totalTerms,queries.count)
        for item in snapshot.items {
            let query = item.term.rawTerm
            let batch = try XCTUnwrap(item.suggestion)
            let response = engine.search(query)
            for result in [batch,response] {
                XCTAssertFalse(result.hits.contains(where:\.isEligibleForExactBatchAccept),query)
                XCTAssertEqual(result.hits.map(\.score),result.hits.map(\.score).sorted(by:>),query)
                if let parts = cases[query] {
                    XCTAssertEqual(result.compoundAlert?.segments.map(\.text),parts,query)
                    XCTAssertTrue(result.compoundAlert?.segments.allSatisfy { !$0.candidates.isEmpty } == true,query)
                    XCTAssertFalse(result.hits.contains { $0.term.code == 10041887 },query)
                } else if query=="高钾" {
                    XCTAssertEqual(result.hits.first?.term.zh,"高钾血症")
                    XCTAssertEqual(result.hits.first?.matchChannel,.c2)
                    XCTAssertEqual(result.hits.first?.clinicalWarning?.type,.crossSOC)
                } else if query=="血氧饱和度下降" {
                    XCTAssertNil(result.compoundAlert)
                    XCTAssertEqual(result.hits.first?.term.code,10033318)
                    XCTAssertEqual(result.hits.first?.matchChannel,.c2)
                }
            }
            if old.contains(query) {
                XCTAssertEqual(batch.hits.first?.term.current,false)
                XCTAssertEqual(batch.hits.first?.term.code,query=="10000001" ? 10000001:10000012)
                XCTAssertEqual(batch.hits.first?.clinicalWarning?.type,.nonCurrentLLT)
            }
            if cases[query] != nil || old.contains(query) {
                await helper.mustThrow { try await session.applyDecision(termID:item.term.id,input:.init(state:.accepted,lltCode:10020539)) }
            }
        }
        let accepted = try await session.acceptExactMatches()
        XCTAssertEqual(accepted.acceptedCount,0)
        for query in ["白蛋白/球蛋白比值降低","AST/ALT比值升高","AST/ALT 比值升高","血氧饱和度降低","中和抗体"] {
            let result = engine.search(query)
            XCTAssertNil(result.compoundAlert,query)
            if query.contains("/") {
                XCTAssertEqual(result.hits.first?.term.code,query.hasPrefix("AST") ? 10092612:10001565)
                XCTAssertEqual(result.hits.first?.matchChannel,query=="AST/ALT比值升高" ? .c0:.c1)
            }
        }
    }

    func testCompoundPageHidesDefaultCodingUntilManualRecode() async throws {
        guard let path = ProcessInfo.processInfo.environment["MEDDRA_EXISTING_INDEX"] else { throw XCTSkip("Licensed dictionary index not configured") }
        let reader = try Mdx2Reader(url:URL(fileURLWithPath:path)), helper = CodingEngineTests()
        let mixed = try CodingSession(listing:helper.listing("AETERM\n10054133\n恶心呕吐\n"),reader:reader)
        try await mixed.suggestBatch()
        let matches = await mixed.itemsPage(filter:.init(text:"10054133"))
        XCTAssertEqual(matches.total,1)
        XCTAssertEqual(matches.items.map(\.rawTerm),["10054133"])

        let session = try CodingSession(listing:helper.listing("AETERM\n恶心呕吐\n"),reader:reader)
        try await session.suggestBatch()
        let snapshot = await session.snapshot()
        let suggestion = try XCTUnwrap(snapshot.items.first?.suggestion)
        XCTAssertNotNil(suggestion.compoundAlert)
        XCTAssertEqual(suggestion.hits.first?.term.code,10054133)
        for text in ["10054133","恶心呕吐预防治疗","Prophylaxis of nausea and vomiting"] {
            let page = await session.itemsPage(filter:.init(text:text))
            XCTAssertEqual(page.total,0,text)
            XCTAssertTrue(page.items.isEmpty,text)
        }
        let raw = await session.itemsPage(filter:.init(text:"恶心呕吐"))
        let row = try XCTUnwrap(raw.items.first)
        XCTAssertNil(row.llt)
        XCTAssertNil(row.pt)
        XCTAssertNil(row.primarySOC)

        try await session.applyDecision(termID:row.id,input:.init(state:.modified,lltCode:10008013,note:"测试人工改码"))
        for text in ["10008013","头疼","10019211","Headache"] {
            let page = await session.itemsPage(filter:.init(text:text))
            XCTAssertEqual(page.total,1,text)
            XCTAssertEqual(page.items.map(\.id),[row.id],text)
            XCTAssertEqual(page.items.first?.llt?.code,10008013)
            XCTAssertEqual(page.items.first?.pt?.code,10019211)
            XCTAssertEqual(page.items.first?.primarySOC?.code,10029205)
        }
    }

    func testReleaseBundleLocalizations() throws {
        let root = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".app")
        defer { try? FileManager.default.removeItem(at:app) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath:"/usr/bin/env")
        process.currentDirectoryURL = root.appendingPathComponent("scripts")
        process.arguments = ["python3","-B","-c","import sys; from build_release import write_bundle_metadata,Path; write_bundle_metadata(Path(sys.argv[1]))",app.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus,0)
        let info = try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
        let fields = try XCTUnwrap(PropertyListSerialization.propertyList(from:info,format:nil) as? [String:Any])
        XCTAssertEqual(fields["CFBundleVersion"] as? String,"4")
        XCTAssertEqual(fields["CFBundleShortVersionString"] as? String,"2.2.0")
        XCTAssertEqual(fields["CFBundleDevelopmentRegion"] as? String,"zh-Hans")
        XCTAssertEqual(fields["CFBundleLocalizations"] as? [String],["zh-Hans","en"])
        for language in ["zh-Hans","en"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath:app.appendingPathComponent("Contents/Resources/\(language).lproj/InfoPlist.strings").path))
        }
    }

    func testChildSMQAndNeutralization() throws {
        try HierarchySMQTests().withReader { reader in
            XCTAssertTrue(reader.exportSMQCSV(code:20000001).contains("\"20000003\",\"0\",\"Child\",\"Child\""))
        }
        for v in ["\ttext","\rtext","\ntext"," =1"," +1"," -1"," @text"] {
            XCTAssertEqual(CSVExporter.neutralized(v),"'"+v)
        }
    }
}
