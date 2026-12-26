import Foundation

// Byte offsets into the source XML. Copy through untouched spans instead of
// serializing a DOM (which can change namespaces, formatting and formulas).
private struct XMLTag {
  let range: Range<Int>, name: String, prefix: String, closing: Bool, empty: Bool
  var attributes = [String: String]()
  var locations = [String: Range<Int>]()
}
private struct TagCursor {
  let bytes: [UInt8]
  var pos = 0
  private static let spaces: [UInt8] = [9, 10, 13, 32]
  mutating func next() throws -> XMLTag? {
    let error = WorkbookArchive.invalid
    while pos < bytes.count {
      guard bytes[pos] == 60 else {
        pos += 1
        continue
      }
      let start = pos
      pos += 1
      guard pos < bytes.count else { throw error }
      if bytes[pos] == 33 || bytes[pos] == 63 {
        let end = Array(
          (bytes[pos] == 63 ? "?>" : bytes[pos...].starts(with: "!--".utf8) ? "-->" : "]]>").utf8)
        while pos < bytes.count && !bytes[pos...].starts(with: end) { pos += 1 }
        guard pos < bytes.count else { throw error }
        pos += end.count
        continue
      }
      let closing = bytes[pos] == 47
      if closing { pos += 1 }
      let n = pos
      while pos < bytes.count && !Self.spaces.contains(bytes[pos])
        && ![47, 62].contains(bytes[pos])
      { pos += 1 }
      let full = String(decoding: bytes[n..<pos], as: UTF8.self)
      let name = full.split(separator: ":").last.map(String.init) ?? ""
      let prefix = String(full.dropLast(name.count))
      var attrs = [String: String]()
      var locations = [String: Range<Int>]()
      while pos < bytes.count {
        if Self.spaces.contains(bytes[pos]) || bytes[pos] == 47 {
          pos += 1
          continue
        }
        if bytes[pos] == 62 {
          pos += 1
          return XMLTag(
            range: start..<pos, name: name, prefix: prefix, closing: closing,
            empty: bytes[pos - 2] == 47,
            attributes: attrs, locations: locations)
        }
        let k = pos
        while pos < bytes.count && bytes[pos] != 61 && !Self.spaces.contains(bytes[pos]) {
          pos += 1
        }
        let key = String(decoding: bytes[k..<pos], as: UTF8.self)
        while pos < bytes.count && (bytes[pos] == 61 || Self.spaces.contains(bytes[pos])) {
          pos += 1
        }
        guard pos < bytes.count && [34, 39].contains(bytes[pos]) else { throw error }
        let quote = bytes[pos]
        pos += 1
        let a = pos
        while pos < bytes.count && bytes[pos] != quote { pos += 1 }
        guard pos < bytes.count else { throw error }
        attrs[key] = String(decoding: bytes[a..<pos], as: UTF8.self)
        locations[key] = a..<pos
        pos += 1
      }
      throw error
    }
    return nil
  }
}

struct ClinicalWorksheet {
  static let titles = ["LLT 编码", "LLT 名称", "PT 编码", "PT 名称", "主 SOC 编码", "主 SOC 名称"]
  static let oids = ["LLTCODE", "LLTTERM", "PTCODE", "PTTERM", "SOCCODE", "SOCTERM"]
  let table: SheetTableModel, values: [Int: [String]]
  var review = false
  static func letters(_ n: Int) -> String {
    var i = n
    var result = ""
    while i > 0 {
      i -= 1
      result = String(UnicodeScalar(65 + i % 26)!) + result
      i /= 26
    }
    return result
  }
  static func column(_ ref: String) throws -> Int {
    let letters = ref.uppercased().utf8.prefix { (65...90).contains($0) }
    guard (1...3).contains(letters.count) else { throw WorkbookArchive.invalid }
    return letters.reduce(0) { $0 * 26 + Int($1) - 64 }
  }
  static func cell(_ ref: String, _ text: String, _ style: String?, prefix p: String = "") throws
    -> String
  {
    guard text.utf16.count <= 32767,
      text.unicodeScalars.allSatisfy({ $0.value >= 32 || [9, 10, 13].contains($0.value) })
    else { throw ListingError.invalidFile("存在超长文本或无效控制字符，未生成副本。") }
    let escaped = text.replacingOccurrences(
      of: "_(?=[xX][0-9a-fA-F]{4}_)", with: "_x005F_", options: .regularExpression
    )
    .replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
    .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\r", with: "&#13;")
    let format = style.map { " s=\"\($0)\"" } ?? ""
    if text.isEmpty { return "<\(p)c r=\"\(ref)\"\(format)/>" }
    return
      "<\(p)c r=\"\(ref)\"\(format) t=\"inlineStr\"><\(p)is><\(p)t xml:space=\"preserve\">\(escaped)</\(p)t></\(p)is></\(p)c>"
  }
  func patch(_ data: Data) throws -> (Data, [String: ExpectedCell]) {
    let bad = WorkbookArchive.invalid
    guard let first = table.headerRows.first, let last = table.headerRows.last else { throw bad }
    var cursor = TagCursor(bytes: Array(data))
    var right = table.columns.count
    var bottom = last
    var dimension: XMLTag?
    var cols: XMLTag?
    var sheetData: XMLTag?
    var mergeEnd: XMLTag?
    var mergeStart: XMLTag?
    var vertical = Set<Int>()
    var colEnd = 0
    var colStyle: String?
    var mergeCount = 0
    var row = 0
    var current: XMLTag?
    var style: String?
    var col = 0
    var ext: Int?
    var rows = [(XMLTag, Int, Int, String?)]()
    while let tag = try cursor.next() {
      let a = tag.attributes
      switch (tag.name, tag.closing) {
      case ("sheetProtection", false), ("tableParts", false):
        throw ListingError.unsafeContent("工作表受保护或包含结构化表格，请另存普通工作表后导出。")
      case ("dimension", false):
        dimension = tag
        if let end = a["ref"]?.split(separator: ":").last {
          right = max(right, try Self.column(String(end)))
          bottom = max(bottom, Int(end.drop(while: { $0.isLetter })) ?? 0)
        }
      case ("sheetData", false): sheetData = tag
      case ("cols", true): cols = tag
      case ("col", false):
        if let end = Int(a["max"] ?? ""), end >= colEnd {
          colEnd = end
          colStyle = a["style"]
        }
      case ("mergeCells", false): mergeStart = tag
      case ("mergeCells", true): mergeEnd = tag
      case ("mergeCell", false), ("f", false):
        if tag.name == "mergeCell" { mergeCount += 1 }
        if let ref = a["ref"], let end = ref.split(separator: ":").last {
          let n = try Self.column(String(end))
          right = max(right, n)
          if tag.name == "mergeCell"
            && ref == "\(Self.letters(n))\(first):\(Self.letters(n))\(last)"
          {
            vertical.insert(n)
          }
        }
      case ("row", false):
        try Task.checkCancellation()
        row = Int(a["r"] ?? "") ?? row + 1
        bottom = max(bottom, row)
        current = tag
        style = nil
        col = 0
        ext = nil
        if tag.empty {
          rows.append((tag, row, tag.range.upperBound - 2, nil))
          current = nil
        }
      case ("c", false) where current != nil:
        col = try a["r"].map(Self.column) ?? col + 1
        right = max(right, col)
        style = a["s"]
      case ("extLst", false) where current != nil && ext == nil: ext = tag.range.lowerBound
      case ("row", true):
        guard let currentTag = current else { throw bad }
        rows.append((currentTag, row, ext ?? tag.range.lowerBound, style))
        current = nil
      default: break
      }
    }
    guard let sheetData, right > 0, right <= 16378, colEnd <= right,
      bottom <= 1_048_576, Set(rows.map { $0.1 }).isSuperset(of: values.keys),
      Set(rows.map { $0.1 }).isSuperset(of: table.headerRows)
    else { throw bad }
    let p = sheetData.prefix
    let endCol = Self.letters(right + 6)
    var edits = [(Range<Int>, String)]()
    var expected = [String: ExpectedCell]()
    func insert(_ at: Int, _ text: String) { edits.append((at..<at, text)) }
    if let ref = dimension?.locations["ref"] { edits.append((ref, "A1:\(endCol)\(bottom)")) }
    let widths = "<\(p)col min=\"\(right+1)\" max=\"\(right+6)\" width=\"22\" customWidth=\"1\"/>"
    if let cols {
      insert(cols.range.lowerBound, widths)
    } else {
      insert(sheetData.range.lowerBound, "<\(p)cols>\(widths)</\(p)cols>")
    }
    let merged = first < last && vertical.contains(right)
    if merged {
      guard let start = mergeStart, let end = mergeEnd else { throw bad }
      if let count = start.locations["count"] { edits.append((count, String(mergeCount + 6))) }
      let blocks = (1...6).map { i in
        let c = Self.letters(right + i)
        return "<\(p)mergeCell ref=\"\(c)\(first):\(c)\(last)\"/>"
      }
      insert(end.range.lowerBound, blocks.joined())
    }
    for (tag, n, at, adjacent) in rows where n >= first {
      let style = adjacent ?? tag.attributes["s"] ?? (colEnd == right ? colStyle : nil)
      guard style.map({ UInt32($0) != nil }) ?? true else { throw bad }
      var text = ""
      let fields =
        n == first
        ? (review ? Self.titles.map { "复核后 " + $0 } : Self.titles) : n == table.headerRows.dropFirst().first && !merged ? (review ? Self.oids.map { "REVIEW_" + $0 } : Self.oids) : values[n]
      for i in 0..<6 {
        let ref = Self.letters(right + i + 1) + String(n)
        let value = fields?[i] ?? ""
        expected[ref] = ExpectedCell(text: value, style: style)
        text += try Self.cell(ref, value, style, prefix: tag.prefix)
      }
      if let spans = tag.locations["spans"] { edits.append((spans, "1:\(right+6)")) }
      if tag.empty {
        edits.append((at..<at + 2, ">" + text + "</\(tag.prefix)row>"))
      } else {
        insert(at, text)
      }
    }
    var out = Data()
    var pos = 0
    for (range, text) in edits.sorted(by: { $0.0.lowerBound < $1.0.lowerBound }) {
      guard range.lowerBound >= pos else { throw bad }
      out.append(data[pos..<range.lowerBound])
      out.append(contentsOf: text.utf8)
      pos = range.upperBound
    }
    out.append(data[pos...])
    return (out, expected)
  }
}

struct ExpectedCell { let text: String, style: String? }
final class WorksheetCheck: NSObject, XMLParserDelegate {
  private var expected: [String: ExpectedCell], current: ExpectedCell?, text = "", failed = false
  init(_ expected: [String: ExpectedCell]) { self.expected = expected }
  func verify(_ data: Data) throws {
    let parser = XMLParser(data: data)
    parser.shouldResolveExternalEntities = false
    parser.delegate = self
    guard parser.parse(), expected.isEmpty, !failed else { throw WorkbookArchive.invalid }
  }
  func parser(
    _ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
    qualifiedName: String?, attributes: [String: String]
  ) {
    guard elementName.split(separator: ":").last == "c", let ref = attributes["r"],
      let cell = expected.removeValue(forKey: ref)
    else { return }
    if attributes["s"] != cell.style || attributes["t"] != (cell.text.isEmpty ? nil : "inlineStr") { failed = true }
    text = ""
    current = cell
  }
  func parser(_ parser: XMLParser, foundCharacters string: String) {
    if current != nil { text += string }
  }
  func parser(
    _ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
    qualifiedName: String?
  ) {
    if elementName.split(separator: ":").last == "c", let cell = current {
      if text != cell.text { failed = true }
      current = nil
    }
  }
}
