import XCTest
@testable import MedDRACore

final class HierarchySMQTests:XCTestCase {
    func fixture(_ root:URL,version:String="29.1") throws -> MedDRARelease {
        let terms:[(String,String,String)] = [("10000100","恶心","Nausea"),("10000101","呕吐","Vomiting"),("10000102","恶心和呕吐","Nausea and vomiting"),("10000103","丙氨酸氨基转移酶升高","Alanine aminotransferase increased"),("10000104","荨麻疹","Urticaria"),("10000105","腹泻","Diarrhoea"),("10000106","水肿","Oedema"),("10000107","心律不齐","Arrhythmia"),("10000108","转氨酶","Transaminases"),("10000109","痉挛","Muscle spasms"),("10000110","瘙痒","Pruritus")]
        for lang in ["English","Chinese"] {
            let d=root.appendingPathComponent("MedDRA_"+version.replacingOccurrences(of:".",with:"_")+"_"+lang)
            try FileManager.default.createDirectory(at:d,withIntermediateDirectories:true)
            let zh=lang=="Chinese"
            var files=["soc":"10022891$\(zh ? "各类检查":"Investigations")$Inv$\n10000002$\(zh ? "胃肠系统疾病":"Gastrointestinal disorders")$Gastro$\n","hlgt":"10000010$Group$\n","hlt":"10000020$High$\n","intl_ord":"1$10000002$\n2$10022891$\n","soc_hlgt":"10022891$10000010$\n10000002$10000010$\n","hlgt_hlt":"10000010$10000020$\n"]
            files["pt"]=terms.map{"\($0.0)$\(zh ? $0.1:$0.2)$\n"}.joined()
            files["llt"]=terms.map{"\($0.0)$\(zh ? $0.1:$0.2)$\($0.0)$$$$$$$Y$$\n"}.joined()+"10000999$Old$10000100$$$$$$$N$$\n"
            files["hlt_pt"]=terms.map{"10000020$\($0.0)$\n"}.joined()
            files["mdhier"]=terms.map{"\($0.0)$10000020$10000010$10022891$Name$High$Group$Inv$Inv$$10022891$Y$\n"}.joined()+"10000100$10000020$10000010$10000002$Name$High$Group$Gastro$Gastro$$10022891$N$\n"
            files["smq_list"]="20000001$Test SMQ$1$Description nausea$Source$Note$29.1$A$A or (B and C)$\n20000002$Inactive$1$Inactive description$Source$Note$29.1$I$N$\n20000003$Child$2$Child description$Source$Note$29.1$A$N$\n"
            files["smq_content"]="20000001$10000100$4$2$A$0$A$29.1$29.1$\n20000001$10000101$5$1$B$1$A$29.1$29.1$\n20000001$10000999$5$1$C$1$I$29.1$29.1$\n20000001$10000104$5$1$D$2$A$29.1$29.1$\n20000001$20000003$0$0$S$0$A$29.1$29.1$\n20000002$10000100$4$2$A$0$A$29.1$29.1$\n20000003$10000110$4$2$A$0$A$29.1$29.1$\n"
            for (name,text) in files { try text.write(to:d.appendingPathComponent(name+".asc"),atomically:true,encoding:.utf8) }
        }
        return try XCTUnwrap(DictionaryDiscovery.scan(roots:[root]).releases.first{$0.version==version})
    }
    func withReader(_ body:(Mdx2Reader)throws->Void) throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let release=try fixture(root),url=root.appendingPathComponent("index.mdx2")
        try Mdx2Builder.build(release:release,destination:url)
        try body(Mdx2Reader(url:url))
    }
    func testHierarchyAndSMQ() throws {
        try withReader { r in
            XCTAssertEqual(r.roots().map(\.code),[10000002,10022891])
            let nausea=try XCTUnwrap(r.term(code:10000100,level:.llt))
            let paths=r.paths(for:nausea)
            XCTAssertEqual(paths.count,2);XCTAssertTrue(paths[0].isPrimary);XCTAssertFalse(paths[1].isPrimary)
            let high=try XCTUnwrap(r.term(code:10000020,level:.hlt))
            XCTAssertEqual(r.children(of:high,offset:1,limit:2).items.count,2)
            XCTAssertEqual(r.children(of:high,offset:999,limit:2).total,11)
            XCTAssertNil(r.smq(code:20000002));XCTAssertNotNil(r.smq(code:20000002,includeNonCurrent:true))
            XCTAssertEqual(r.smq(code:20000001)?.algorithm,"A or (B and C)")
            XCTAssertEqual(r.smqMembers(code:20000001).total,4)
            XCTAssertEqual(r.smqMembers(code:20000001,includeNonCurrent:true).total,5)
            XCTAssertEqual(r.smqMembers(code:20000001,category:"C",includeNonCurrent:true).items.first?.status,"I")
            XCTAssertEqual(r.smqMembers(code:20000001,category:"D").items.first?.weight,2)
            XCTAssertEqual(r.smqMembers(code:20000001,scope:2).items.first?.scopeLabelZh,"狭义")
            XCTAssertEqual(r.smqs(containing:nausea).map(\.code),[20000001])
            XCTAssertEqual(r.smqs(containing:try XCTUnwrap(r.term(code:10000110,level:.llt))).map(\.code),[20000001,20000003])
            XCTAssertEqual(r.searchSMQ("10000100").map(\.code),[20000001])
            XCTAssertEqual(r.searchSMQ("description nausea").map(\.code),[20000001])
            XCTAssertTrue(r.exportSMQCSV(code:20000001).hasPrefix("\u{feff}"))
            XCTAssertFalse(r.exportSMQCSV(code:20000001).contains("10000999"))
            XCTAssertTrue(r.exportSMQCSV(code:20000001,includeNonCurrent:true).contains("10000999"))
        }
    }
    func testSearchSafetyPinyinAndBoolean() throws {
        try withReader { r in
            let e=SearchEngine(reader:r)
            XCTAssertFalse(e.search("Old").hits.contains{$0.term.code==10000999})
            var currency=SearchOptions();currency.includeNonCurrent=true
            XCTAssertEqual(e.search("Old",options:currency).hits.first?.term.code,10000999)
            XCTAssertFalse(e.search("Old",options:currency).hits.first!.isEligibleForExactBatchAccept)
            XCTAssertTrue(e.search("Nausea").hits.first!.isEligibleForExactBatchAccept)
            XCTAssertFalse(e.search("nausea").hits.first!.isEligibleForExactBatchAccept)
            XCTAssertFalse(e.search("10000100").hits.first!.isEligibleForExactBatchAccept)
            XCTAssertNotNil(e.search("恶心呕吐").compoundAlert)
            XCTAssertNil(e.search("恶心和呕吐").compoundAlert)
            XCTAssertEqual(e.search("ALT↑").hits.first?.term.code,10000103)
            XCTAssertFalse(e.search("altered").hits.contains{$0.matchChannel == .c2})
            for (query,code): (String,UInt32) in [("寻麻疹",10000104),("xmz",10000104),("xunmazhen",10000104),("腹泄",10000105),("浮仲",10000106),("心律不奇",10000107),("转氨梅",10000108),("转安酶",10000108),("痉峦",10000109),("搔痒",10000110)] {
                XCTAssertTrue(e.search(query).hits.prefix(5).contains{$0.term.code==code},query)
            }
            var o=SearchOptions();o.levels=[.llt];o.socCodes=[10000002]
            XCTAssertEqual(e.advanced(SearchCondition("Nausea"),SearchCondition("vomiting"),operation:.not,options:o).map(\.code),[10000100])
            o.socCodes=[]
            let exact=SearchCondition("Nausea",operation:.exact), empty=SearchCondition("  ")
            XCTAssertEqual(e.advanced(exact,empty,operation:.and,options:o).map(\.code),[10000100])
            XCTAssertEqual(e.advanced(empty,exact,operation:.and,options:o).map(\.code),[10000100])
            XCTAssertTrue(e.advanced(empty,empty,operation:.and,options:o).isEmpty)
            XCTAssertEqual(e.advanced(SearchCondition("Nausea"),SearchCondition("vomiting"),operation:.and,options:o).map(\.code),[10000102])
            XCTAssertEqual(e.advanced(SearchCondition("Nausea",operation:.exact),SearchCondition("Vomiting",operation:.exact),operation:.or,options:o).count,2)
        }
    }
    func testOfficialSynonymGroupsAreDeterministic() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        _ = try fixture(root)
        let mdb=root.appendingPathComponent("MDB4")
        try FileManager.default.createDirectory(at:mdb,withIntermediateDirectories:true)
        try "queasy$feeling$101$\nNausea$feeling$102$\n".write(to:mdb.appendingPathComponent("meddra_synonym_english.asc"),atomically:true,encoding:.utf8)
        let release=try XCTUnwrap(DictionaryDiscovery.scan(roots:[root]).releases.first)
        XCTAssertEqual(release.synonymFiles.count,1)
        XCTAssertThrowsError(try Mdx2Builder.validateDestination(release:release,destination:mdb.appendingPathComponent("index.mdx2")))
        let a=root.appendingPathComponent("a.mdx2"),b=root.appendingPathComponent("b.mdx2")
        try Mdx2Builder.build(release:release,destination:a)
        try Mdx2Builder.build(release:release,destination:b)
        XCTAssertEqual(try Data(contentsOf:a),try Data(contentsOf:b))
        let engine=SearchEngine(reader:try Mdx2Reader(url:a))
        XCTAssertEqual(engine.search("queasy").hits.first?.term.code,10000100)
        XCTAssertEqual(engine.search("queasy").hits.first?.matchChannel,.c2)
    }
    func testDuplicateLiteralAndDiacriticFilters() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let original=try fixture(root)
        for (language,folder) in original.directories {
            let url=folder.appendingPathComponent("llt.asc")
            let old=try String(contentsOf:url,encoding:.utf8)
            let name=language=="en" ? "Nausea":"恶心"
            try (old+"10000888$\(name)$10000100$$$$$$$Y$$\n10000889$Café$10000100$$$$$$$Y$$\n").write(to:url,atomically:true,encoding:.utf8)
        }
        let release=try XCTUnwrap(DictionaryDiscovery.scan(roots:[root]).releases.first)
        let url=root.appendingPathComponent("index.mdx2")
        try Mdx2Builder.build(release:release,destination:url)
        let e=SearchEngine(reader:try Mdx2Reader(url:url))
        XCTAssertFalse(e.search("Nausea").hits.contains{$0.isEligibleForExactBatchAccept})
        var options=SearchOptions();options.levels=[.llt]
        let a=SearchCondition("cafe",operation:.exact),b=SearchCondition("not-present")
        XCTAssertEqual(e.advanced(a,b,operation:.not,options:options).map(\.code),[10000889])
        XCTAssertEqual(e.search("cafe",options:options).hits.first?.term.code,10000889)
        options.ignoreDiacritics=false
        XCTAssertFalse(e.search("cafe",options:options).hits.contains { $0.term.code==10000889 })
        XCTAssertEqual(e.search("CAFÉ",options:options).hits.first?.term.code,10000889)
        XCTAssertTrue(e.advanced(a,b,operation:.not,options:options).isEmpty)
    }
    func testLibraryLRUAndCancellation() async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let library=MedDRALibrary(cacheDirectory:root.appendingPathComponent("cache"))
        for version in ["28.1","29.0","29.1"] { let r=try fixture(root,version:version);_ = try await library.release(r) }
        let cached=await library.cachedVersions;XCTAssertEqual(cached,["29.0","29.1"])
        let release=try fixture(root,version:"30.0")
        let task=Task { try await library.release(release) };task.cancel()
        do { _ = try await task.value;XCTFail("Cancellation must throw") } catch is CancellationError {} 
    }
}
