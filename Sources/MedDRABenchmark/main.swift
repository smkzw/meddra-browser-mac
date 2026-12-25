import Foundation
import Darwin
import MedDRACore

func rss()->Int64 { var r=rusage();getrusage(RUSAGE_SELF,&r);return Int64(r.ru_maxrss) }
let args=CommandLine.arguments
let mode=args[1], url=URL(fileURLWithPath:args[2])
let start=CFAbsoluteTimeGetCurrent()
if mode=="build" {
    let result=try DictionaryDiscovery.scan(roots:[URL(fileURLWithPath:args[3])])
    guard let release=result.releases.first(where:{$0.version=="29.1" && $0.isBilingual}) else { fatalError("29.1 missing") }
    try Mdx2Builder.build(release:release,destination:url) { progress in print("STAGE \(progress.stage) seconds=\(CFAbsoluteTimeGetCurrent()-start)") }
    print("BUILD seconds=\(CFAbsoluteTimeGetCurrent()-start) peak_rss=\(rss()) bytes=\(try FileManager.default.attributesOfItem(atPath:url.path)[.size]!)")
} else {
    let reader=try Mdx2Reader(url:url)
    print("READER load_ms=\((CFAbsoluteTimeGetCurrent()-start)*1000) peak_rss=\(rss()) count=\(reader.count)")
    if args.count>3 {
        struct Golden:Decodable { let query:String;let category:String;let expectedPT:[UInt32];let compound:Bool;let allowExact:Bool }
        let gold=try JSONDecoder().decode([Golden].self,from:Data(contentsOf:URL(fileURLWithPath:args[3])))
        let engine=SearchEngine(reader:reader)
        var one=0,five=0,mrr=0.0,denominator=0,compoundMiss=0,unsafe=0,times=[Double]()
        for g in gold {
            let before=CFAbsoluteTimeGetCurrent();let response=engine.search(g.query)
            let elapsed=(CFAbsoluteTimeGetCurrent()-before)*1000;times.append(elapsed)
            if elapsed>15 { print("SLOW \(g.query) ms=\(elapsed)") }
            if g.compound {
                if response.compoundAlert==nil { compoundMiss+=1 }
            } else {
                denominator+=1
                let rank=response.hits.firstIndex{g.expectedPT.contains($0.term.level == .llt ? $0.term.parentPT:$0.term.code)}.map{$0+1}
                if let rank { if rank==1 {one+=1};if rank<=5 {five+=1};mrr+=1/Double(rank) }
                if rank == nil || rank!>1 { print("MISS \(g.query) rank=\(rank ?? 0) top=\(response.hits.prefix(3).map{ $0.term.zh+"/"+$0.term.en }.joined(separator:" | "))") }
            }
            if !g.allowExact && response.hits.contains(where:{$0.isEligibleForExactBatchAccept}) { unsafe+=1;print("UNSAFE \(g.query)") }
        }
        times.sort()
        print("GOLDEN total=\(gold.count) ranked=\(denominator) recall1=\(Double(one)/Double(denominator)) recall5=\(Double(five)/Double(denominator)) mrr=\(mrr/Double(denominator)) compoundMiss=\(compoundMiss) unsafe=\(unsafe) median_ms=\(times[times.count/2]) p95_ms=\(times[Int(Double(times.count-1)*0.95)]) peak_rss=\(rss())")
    }
}
