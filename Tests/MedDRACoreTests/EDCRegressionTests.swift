import XCTest

@testable import MedDRACore

final class EDCRegressionTests: XCTestCase {
    func testPrivateWorkbooks() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["MEDDRA_EDC_DIR"], let index = env["MEDDRA_EXISTING_INDEX"] else {
            throw XCTSkip("需配置私有工作簿副本及授权索引")
        }
        let base = URL(fileURLWithPath: dir).resolvingSymlinksInPath()
        guard base.path.hasPrefix("/private/tmp/") || base.path.hasPrefix("/tmp/"),
            (try FileManager.default.attributesOfItem(atPath: base.path)[.posixPermissions] as? NSNumber)?.intValue == 0o700
        else {
            throw CodingError.invalidDraft("请使用 /tmp 下的私有目录")
        }
        let reader = try Mdx2Reader(url: URL(fileURLWithPath: index))
        let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "scripts")
        var total = 0
        for i in 0..<8 {
            let url = base.appending(path: "\(i).xlsx")
            let temp = base.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(
                at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: temp) }
            let doc = try ListingParser.parse(url: url)
            let focus = doc.focusGroup
            let selected = doc.defaultCodingSelection()
            if i == 1 {
                let lab = doc.summaries.flatMap(\.columns).first { $0.oid == "ALRTERM" }
                XCTAssertEqual(lab?.suspectedLabResults,true)
                XCTAssertNotNil(lab?.suggestedCodingType)
            }
            let auditNames = doc.defaultAuditSelection()
            XCTAssertEqual(auditNames, Set(focus.auditCoreSheets.map(\.name)))
            XCTAssertEqual(Set(selected.map(\.sheetName)), Set(focus.codingCoreSheets.map(\.name)))
            XCTAssertTrue(selected == focus.codingCoreSheets.flatMap(\.suggestedColumns))
            XCTAssertFalse(selected.contains { $0.codingType == .other })
            XCTAssertEqual(selected.count, [3,5,5,5,3,5,5,5][i])
            let core = Set(focus.coreSheets.map(\.name))
            XCTAssertTrue(focus.coreSheets.allSatisfy { !$0.isDirectory })
            XCTAssertTrue(Set(selected.map(\.sheetName)).isSubset(of: core))
            XCTAssertTrue(focus.samples.values.allSatisfy { $0.count <= 3 })
            XCTAssertEqual(focus.coreSheets.count + focus.collapsedSheets.count, doc.summaries.count)
            let verified = try ListingParser.prepareSelection(doc, sheetNames: Set(selected.map(\.sheetName)))
            XCTAssertTrue(verified.defaultCodingSelection() == selected)
            let listing = try ListingParser.extract(verified, columnOverrides: selected, selectedMetaColumns: doc.suggestedMetaColumns)
            XCTAssertTrue(Set(listing.selectedMetaColumns) == Set(doc.suggestedMetaColumns))
            let audit = try AuditEngine(document: doc, reader: reader)
            XCTAssertEqual(Set(audit.rows.map(\.id)).count, audit.rows.count)
            XCTAssertEqual(audit.rows.count, [0,4,1616,4534,1195,458,922,63][i])
            XCTAssertTrue(audit.rows.allSatisfy { auditNames.contains($0.id.sheet) })
            XCTAssertEqual(listing.occurrenceCount, [1617,4659,1728,4534,1089,353,886,1776][i])
            total += listing.occurrenceCount
            let session = try CodingSession(listing: listing, reader: reader)
            try await session.suggestBatch()
            let tables = await session.sheetTables()
            XCTAssertEqual(tables.flatMap(\.rows).filter { $0.termID != nil }.count,listing.occurrenceCount)
            XCTAssertEqual(tables.map(\.originalOrderIndex),tables.map(\.originalOrderIndex).sorted())
            if i == 0 {
                let ids = await session.aiEligibleIDs
                XCTAssertEqual(ids.count,480)
                XCTAssertEqual(tables.flatMap(\.rows).count,1807)
                XCTAssertEqual(tables.flatMap(\.rows).filter { $0.coding?.triage == .aiPending }.count,683)
            }
            if i == 3 {
                let width = tables.map { $0.columns.count }.max()!
                XCTAssertEqual(width,63)
                // Stress fixture only. The UI keeps the five native schemas separate.
                let allRows = tables.flatMap(\.rows).filter { $0.termID != nil }.map { row in
                    SheetRowHandle(originalRowNumber:row.originalRowNumber,
                        cells:row.cells + Array(repeating:"",count:width-row.cells.count),termIDs:row.termIDs,coding:row.coding)
                }
                XCTAssertEqual(allRows.count,4534)
                let specs = (0..<width).map { SheetColumnSpec(index:$0,title:"",tooltip:"",oid:nil,isSensitive:false) }
                var combined = SheetTableModel(name:"stress",order:0,columns:specs,headerRows:[1],rows:allRows)
                combined.indexCoding()
                let all = Set(allRows.map { $0.cells[0].isEmpty ? ColumnFilterSpec.blank : $0.cells[0] })
                V24Tests.measure(combined,filters:[.init(columnKey:"raw.0",selectedValues:all)],key:"term")
                for table in tables {
                    let values = Set(table.rows.map { $0.cells[0].isEmpty ? ColumnFilterSpec.blank : $0.cells[0] })
                    V24Tests.measure(table,filters:[.init(columnKey:"raw.0",selectedValues:values)],key:"term")
                }
            }
            let mode = await session.mode
            let reviewed = await session.reviewRows.count
            XCTAssertEqual(reviewed,[0,0,1616,4534,1089,342,712,0][i])
            let expectedMode: WorkbenchMode = (2...6).contains(i) ? .review : .coding
            XCTAssertEqual(mode,expectedMode)
            XCTAssertEqual(doc.defaultWorkbenchMode,expectedMode)
            let reviewRows = tables.flatMap(\.rows).filter { $0.submitted != nil }
            if i == 5 || i == 6 {
                let expected = i == 5 ? 339 : 627
                // Count the original, nonempty LLT code cells independently of AuditField.
                let originalCount = tables.reduce(0) { total, sheet in
                    let cols = sheet.columns.filter { ($0.oid ?? $0.title).hasSuffix("_LLT_CD") }
                    return total + sheet.rows.filter { row in
                        cols.contains { UInt32(row.cells[$0.index]) != nil }
                    }.count
                }
                XCTAssertEqual(originalCount,expected)
                XCTAssertEqual(reviewRows.compactMap { $0.submitted?.submittedLLT }.count,expected)
                XCTAssertEqual(audit.rows.compactMap(\.submittedLLT).count,expected)
                XCTAssertTrue(reviewRows.allSatisfy { $0.effective == nil })
            }
            if i == 2 || i == 3 {
                let differences = reviewRows.filter { row in
                    guard let original = row.submitted, original.risk == .ok,
                          let old = original.submittedLLT, let new = row.proposed?.llt?.code else { return false }
                    return old != new
                }
                XCTAssertEqual(differences.count,i == 2 ? 203 : 575)
                XCTAssertTrue(differences.allSatisfy { $0.reviewStatus == .needsReview && !$0.findings.isEmpty })
                XCTAssertEqual(differences.filter { $0.candidateDifference == .soc }.count,i == 2 ? 37 : 132)
                XCTAssertEqual(differences.filter { $0.candidateDifference == .pt || $0.candidateDifference == .soc }.count,i == 2 ? 122 : 314)
            }
            let excel = try await session.exportClinicalExcel(to:temp.appending(path:"test.xlsx"))
            if mode == .review { XCTAssertEqual(excel.codedRows,0) }
            XCTAssertEqual(excel.sheetCount,tables.count)
            XCTAssertEqual(excel.codedRows+excel.blankRows,tables.flatMap(\.rows).count)
            _ = try await session.exportBundle(to: temp.appending(path: "bundle"), scope: .all)
            let mapping = selected.map { c -> [String: Any] in
                let end = verified.summaries.first { $0.name == c.sheetName }?.headerRows.max() ?? 0
                return ["sheet": c.sheetName, "column": c.columnIndex, "role": c.codingType.rawValue, "headerEnd": end]
            }
            try JSONSerialization.data(withJSONObject: mapping).write(to: temp.appending(path: "mapping.json"))
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = [
                "python3", "-B", "-c",
                """
                import sys
                from pathlib import Path
                sys.path.insert(0,sys.argv[1])
                from run_real_edc_suite import reconcile
                stats=reconcile(Path(sys.argv[2]),Path(sys.argv[3]))
                assert stats['directoryRows']==0 and stats['sourceNonempty']==int(sys.argv[4])
                """, scripts.path, url.path, temp.path, String(listing.occurrenceCount),
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, "workbook \(i)")
            print(
                "EDC \(i) sheets=\(doc.summaries.count) coding=\(focus.codingCoreSheets.count) auditSheets=\(auditNames.count) positions=\(listing.occurrenceCount) audit=\(audit.rows.count) mode=\(mode.rawValue) submitted=\(reviewed) reconciliation=\(process.terminationStatus)"
            )
        }
        XCTAssertEqual(total, 16642)
    }
}
