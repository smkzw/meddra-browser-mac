import Foundation
import Darwin
import MedDRACore

func runEDCSuite(input:URL,index:URL,output:URL) async throws {
    func elapsed(_ start:Double)->Double { CFAbsoluteTimeGetCurrent()-start }
    let started=CFAbsoluteTimeGetCurrent()
    let previewDocument=try ListingParser.parse(url:input)
    let preview=elapsed(started)
    let document=try ListingParser.prepareSelection(previewDocument,sheetNames:Set(previewDocument.suggestedColumns.map(\.sheetName)))
    let selected=document.suggestedColumns.filter { $0.codingType != .cm }
    let extraction=try ListingParser.extract(document,columnOverrides:selected,selectedMetaColumns:[])
    let extract=elapsed(started)-preview
    let reader=try Mdx2Reader(url:index)
    let session=try CodingSession(listing:extraction,reader:reader)
    let suggestionStart=CFAbsoluteTimeGetCurrent()
    try await session.suggestBatch()
    let suggestion=elapsed(suggestionStart)
    let snapshot=await session.snapshot()
    var accepted=false,modified=false,queried=false
    for item in snapshot.items {
        if !queried && item.suggestion?.compoundAlert != nil { try await session.applyDecision(termID:item.term.id,input:DecisionInput(state:.querySplit));queried=true }
        else if let code=item.suggestion?.hits.first?.term.code {
            if !accepted && item.suggestion?.compoundAlert == nil { try await session.applyDecision(termID:item.term.id,input:DecisionInput(state:.accepted,lltCode:code));accepted=true }
            else if !modified { try await session.applyDecision(termID:item.term.id,input:DecisionInput(state:.modified,lltCode:code,note:"Synthetic workflow verification only"));modified=true }
        }
        if accepted && modified && queried { break }
    }
    _ = try await session.saveDraftPack(to:output.appendingPathComponent("draft.json"))
    guard case .ready(let pack)=try await DraftPack.decodeDraftPack(url:output.appendingPathComponent("draft.json"),currentRelease:reader.dictionaryVersion,currentSignature:reader.sourceSignature) else { throw CodingError.invalidDraft("Roundtrip identity") }
    let restored=try CodingSession(draft:pack,reader:reader)
    let restoredSnapshot=await restored.snapshot(), reviewed=await session.snapshot()
    guard restoredSnapshot.items.map(\.decision) == reviewed.items.map(\.decision) else { throw CodingError.invalidDraft("Roundtrip decisions") }
    let bundle=try await session.exportBundle(to:output.appendingPathComponent("bundle"))
    let mappings=selected.map { target -> [String:Any] in
        let summary=document.summaries.first { $0.name == target.sheetName }!
        return ["sheet":target.sheetName,"column":target.columnIndex,"headerEnd":summary.headerRows.max() ?? 0,"role":target.codingType.rawValue]
    }
    try JSONSerialization.data(withJSONObject:mappings).write(to:output.appendingPathComponent("mapping.json"))
    var usage=rusage();getrusage(RUSAGE_SELF,&usage)
    let stats:[String:Any] = ["sheets":document.summaries.count,"selectedColumns":selected.count,"previewSeconds":preview,"extractSeconds":extract,"suggestionSeconds":suggestion,"terms":extraction.terms.count,"occurrences":extraction.occurrenceCount,"peakRSS":usage.ru_maxrss,"revision":bundle.revision,"draftRoundtrip":true,"reviewAccepted":accepted,"reviewModified":modified,"reviewCompound":queried]
    print(String(decoding:try JSONSerialization.data(withJSONObject:stats,options:.sortedKeys),as:UTF8.self))
}
