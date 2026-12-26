import Darwin
import Foundation

public struct ExcelExportReceipt: Sendable {
  public let url: URL, sheetCount: Int, codedRows: Int, blankRows: Int, generatedFromText: Bool
}

public enum ClinicalExcelExporter {
  private static func generated(_ source: WorkbookSource, ext: String, plan: ClinicalWorksheet)
    throws -> (Data, [String: ExpectedCell])
  {
    let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    let width = plan.table.columns.count
    guard width <= 16378 else { throw WorkbookArchive.invalid }
    var xml =
      "<worksheet xmlns=\"\(ns)\"><cols><col min=\"1\" max=\"\(width)\" width=\"18\" customWidth=\"1\"/></cols><sheetData>"
    try ListingParser.readDelimited(
      source.bytes, delimiter: ext == "tsv" ? "\t" : nil, limits: ImportLimits()
    ) { row in
      let style = plan.table.headerRows.contains(row.number) ? "1" : "0"
      xml += "<row r=\"\(row.number)\">"
      for i in row.cells.keys.sorted() {
        xml += try ClinicalWorksheet.cell(
          ClinicalWorksheet.letters(i + 1) + String(row.number), row.cells[i]!, style)
      }
      xml += "</row>"
    }
    xml += "</sheetData></worksheet>"
    return try plan.patch(Data(xml.utf8))
  }
  private static func template() -> [String: Data] {
    let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
    let rel = "http://schemas.openxmlformats.org/package/2006/relationships"
    let mime = "application/vnd.openxmlformats-officedocument.spreadsheetml"
    return [
      "[Content_Types].xml": """
      <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="\(mime).sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="\(mime).worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="\(mime).styles+xml"/></Types>
      """,
      "_rels/.rels": """
      <Relationships xmlns="\(rel)"><Relationship Id="rId1" Type="\(r)/officeDocument" Target="xl/workbook.xml"/></Relationships>
      """,
      "xl/workbook.xml": """
      <workbook xmlns="\(ns)" xmlns:r="\(r)"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>
      """,
      "xl/_rels/workbook.xml.rels": """
      <Relationships xmlns="\(rel)"><Relationship Id="rId1" Type="\(r)/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="\(r)/styles" Target="styles.xml"/></Relationships>
      """,
      "xl/styles.xml": """
      <styleSheet xmlns="\(ns)"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
      """,
    ].mapValues { Data($0.utf8) }
  }

  static func write(
    _ listing: ListingExtraction, rows: [EffectiveOccurrence], reader: Mdx2Reader,
    to url: URL, targets: [String: Int], mode: WorkbenchMode = .coding,
    unlinked: [ReviewRowID:AuditResolution] = [:]
  ) throws -> ExcelExportReceipt {
    guard let source = listing.source, let store = listing.sheetStore, !store.sheets.isEmpty else {
      throw ListingError.invalidFile("请先重新关联原文件。")
    }
    guard url.isFileURL, url.pathExtension.lowercased() == "xlsx",
      !FileManager.default.fileExists(atPath: url.path)
    else { throw ListingError.invalidFile("请选择新的 Excel 文件名，不能覆盖已有文件。") }
    try source.verify()
    let ext = (listing.sourceFilename as NSString).pathExtension.lowercased()
    guard ["csv", "tsv", "txt", "xlsx"].contains(ext) else {
      throw ListingError.unsafeContent("请先另存为无宏的 XLSX。")
    }
    let original = ext == "xlsx" ? try ListingZIP(source.bytes, limits: ImportLimits()) : nil
    if original?.entries.keys.contains(where: {
      $0.lowercased().contains("vbaProject.bin".lowercased())
        || $0.lowercased().hasPrefix("_xmlsignatures/")
    }) == true {
      throw ListingError.unsafeContent("不支持修改带签名或宏的工作簿。")
    }
    var changes = original == nil ? template() : [String: Data]()
    var checks = [String: [String: ExpectedCell]]()
    var coded = 0
    var blank = 0
    for sheet in store.sheets {
      let options = listing.columnOverrides.filter { $0.sheetName == sheet.sheetName }.map(
        \.columnIndex)
      guard let column = targets[sheet.sheetName] ?? (options.count == 1 ? options.first : nil),
        options.contains(column)
      else {
        throw ListingError.invalidColumn("每张工作表请选择一个需要回填的原话列。")
      }
      var values = [Int: [String]]()
      for item in rows
      where item.occurrence.sheet == sheet.sheetName && item.occurrence.column == column
        && item.row.status.exportable && (mode == .coding || item.decision.isSigned)
      {
        let decision = item.decision
        let term = ListingTerm(
          id: item.row.id, rawTerm: item.row.rawTerm, codingType: item.row.domain,
          occurrences: [item.occurrence])
        try CodingSession.validateDecision(decision, term: term, reader: reader)
        let (l, p, s) = try CodingSession.validatedCodes(
          llt: decision.lltCode, pt: decision.ptCode, reader: reader)
        values[item.occurrence.row] = [
          String(l.code), l.zh.isEmpty ? l.en : l.zh, String(p.code), p.zh.isEmpty ? p.en : p.zh,
          String(s.code), s.zh.isEmpty ? s.en : s.zh,
        ]
      }
      if mode == .review {
        for (id, resolution) in unlinked where id.sheet == sheet.sheetName && id.column == column && !resolution.query {
          let (l,p,s) = try CodingSession.validatedCodes(llt:resolution.lltCode,pt:nil,reader:reader)
          values[id.row] = [String(l.code),CodingName(l).primary,String(p.code),CodingName(p).primary,String(s.code),s.zh.isEmpty ? s.en : s.zh]
        }
      }
      let plan = ClinicalWorksheet(table: sheet, values: values, review: mode == .review)
      let part = sheet.part ?? "xl/worksheets/sheet1.xml"
      let result: (Data, [String: ExpectedCell])
      if let original {
        result = try plan.patch(original.content(part))
      } else {
        result = try generated(source, ext: ext, plan: plan)
      }
      changes[part] = result.0
      checks[part] = result.1
      coded += values.count
      blank += sheet.rows.count - values.count
    }
    let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? file.close() }
    try WorkbookArchive(output: file).write(original: original, changes: changes)
    try file.close()
    try WorkbookArchive.verify(url, original: original, changes: changes, checks: checks)
    try source.verify()
    return .init(
      url: url, sheetCount: store.sheets.count, codedRows: coded, blankRows: blank,
      generatedFromText: original == nil)
  }
}
