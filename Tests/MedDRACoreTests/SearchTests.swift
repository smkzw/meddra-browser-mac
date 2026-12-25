import XCTest
@testable import MedDRACore

final class SearchTests:XCTestCase {
    func testLinguisticsAndRules() {
        XCTAssertEqual(ClinicalLinguistics.normalize("ＡＬＴ⬆"),"alt↑")
        XCTAssertEqual(ClinicalLinguistics.englishKey("oedemas"),ClinicalLinguistics.englishKey("edema"))
        XCTAssertEqual(ClinicalLinguistics.distance("CA","ABC"),2)
        XCTAssertEqual(ClinicalLinguistics.distance("headcahe","headache"),1)
        let plan=ClinicalLinguistics.plan("注射部位轻度红斑")
        XCTAssertEqual(plan.core,"注射部位红斑");XCTAssertEqual(plan.removedModifiers,["轻度"])
        XCTAssertEqual(ClinicalLinguistics.plan("给药后一过性头晕").core,"头晕")
        XCTAssertEqual(ClinicalLinguistics.compoundSegments("注射部位红肿硬结").count,3)
        XCTAssertGreaterThanOrEqual(PinyinIndex.coveredCharacterCount,6700)
        XCTAssertTrue(PinyinIndex.keys("荨麻疹").full.contains("xunmazhen"))
        XCTAssertTrue(PinyinIndex.keys("荨麻疹").initials.contains("xmz"))
        for (a,b) in [("寻麻疹","荨麻疹"),("转氨梅","转氨酶"),("转安酶","转氨酶"),("腹泄","腹泻"),("搔痒","瘙痒"),("痉峦","痉挛"),("浮仲","浮肿"),("心律不奇","心律不齐")] {
            XCTAssertFalse(Set(PinyinIndex.keys(a).fuzzy).intersection(PinyinIndex.keys(b).fuzzy).isEmpty,"\(a) / \(b)")
        }
        let rules=ClinicalLinguistics.rules
        XCTAssertGreaterThanOrEqual(rules.filter{$0.tier=="L1"}.count,72)
        XCTAssertGreaterThanOrEqual(rules.filter{$0.tier=="L2"}.count,120)
        XCTAssertEqual(rules.filter{$0.tier=="L3"}.count,26)
        XCTAssertFalse(rules.contains{$0.source=="恶心呕吐"})
        for rule in rules where rule.tier=="L3" {
            XCTAssertTrue(["cross_soc","upcoding_risk","ambiguous","distinct_pt"].contains(rule.warningType ?? ""))
            XCTAssertFalse(rule.note.isEmpty)
        }
    }
    func testRealGoldenWhenConfigured() throws {
        guard let path=ProcessInfo.processInfo.environment["MEDDRA_EXISTING_INDEX"] else { throw XCTSkip("Licensed dictionary index not configured") }
        struct Golden:Decodable { let query:String;let expectedPT:[UInt32];let compound:Bool;let allowExact:Bool }
        let root=URL(fileURLWithPath:#filePath).deletingLastPathComponent()
        let items=try JSONDecoder().decode([Golden].self,from:Data(contentsOf:root.appendingPathComponent("Resources/golden_clinical_queries.json")))
        XCTAssertGreaterThanOrEqual(items.count,120)
        let reader=try Mdx2Reader(url:URL(fileURLWithPath:path)),engine=SearchEngine(reader:reader)
        var n=0,one=0,five=0,mrr=0.0
        for item in items {
            let response=engine.search(item.query)
            if item.compound { XCTAssertNotNil(response.compoundAlert,item.query);XCTAssertTrue(response.compoundAlert!.segments.allSatisfy{!$0.candidates.isEmpty},item.query) }
            else {
                n+=1
                if let rank=response.hits.firstIndex(where:{item.expectedPT.contains($0.term.level == .llt ? $0.term.parentPT:$0.term.code)}).map({$0+1}) { one += rank==1 ? 1:0;five += rank<=5 ? 1:0;mrr += 1/Double(rank) }
            }
            if !item.allowExact { XCTAssertFalse(response.hits.contains{$0.isEligibleForExactBatchAccept},item.query) }
        }
        XCTAssertGreaterThanOrEqual(Double(one)/Double(n),0.85)
        XCTAssertGreaterThanOrEqual(Double(five)/Double(n),0.96)
        XCTAssertGreaterThanOrEqual(mrr/Double(n),0.90)
        XCTAssertFalse(engine.search("altered").hits.contains{$0.matchChannel == .c2 && $0.explanationZh.contains("ALT")})
        for query in ["ALT↑","WBC↓","PLT↓","Hb↓"] {
            let hits=engine.search(query).hits.filter{$0.matchChannel == .c2}
            XCTAssertFalse(hits.isEmpty)
            XCTAssertTrue(hits.allSatisfy{$0.primarySOC?.en=="Investigations"})
        }
        for rule in ClinicalLinguistics.rules where rule.tier=="L1" {
            let source=reader.table.ids("raw:"+rule.source).compactMap{reader.term(at:Int($0))}.filter{$0.level == .llt && $0.current}
            let targets=reader.table.ids("raw:"+rule.target).compactMap{reader.term(at:Int($0))}.filter{$0.level == .llt && $0.current}
            if !source.isEmpty && !targets.isEmpty {
                let a=Set(source.map(\.primarySOC)),b=Set(targets.map(\.primarySOC))
                XCTAssertFalse(a.intersection(b).isEmpty,"L1 SOC conflict: \(rule.source) -> \(rule.target)")
            }
        }
    }
}
