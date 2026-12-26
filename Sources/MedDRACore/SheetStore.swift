import CryptoKit
import Foundation

public struct WorkbookSource: Sendable {
  public let fingerprint: String
  let bytes: Data
  let url: URL?
  init(_ data: Data, url: URL?) {
    bytes = data
    self.url = url
    fingerprint = Self.hash(data)
  }
  static func hash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  func verify() throws {
    guard Self.hash(bytes) == fingerprint,
      try url.map({ try Self.hash(Data(contentsOf: $0)) == fingerprint }) ?? true
    else { throw ListingError.invalidFile("原文件已变更，请重新导入。") }
  }
}

public struct SheetColumnSpec: Sendable {
  public let index: Int, title: String, tooltip: String, oid: String?, isSensitive: Bool
  public var key: String { "raw.\(index)" }
}
public struct SheetRowHandle: Sendable {
  public let originalRowNumber: Int, cells: [String], termIDs: [Int: String]
  public var termID: String? { termIDs.min { $0.key < $1.key }?.value }
  public internal(set) var isException = false
  public internal(set) var coding: CodingRowSummary?
  public internal(set) var submitted: AuditRow?
  public internal(set) var proposed, effective: CodingRowSummary?
  public internal(set) var findings: [AuditFinding] = []

  public enum ReviewStatus: Sendable { case consistent, needsReview, query, resolved }
  public enum CandidateDifference: String, Sendable {
    case llt = "建议换 LLT", pt = "建议改码 · 跨 PT", soc = "建议改码 · 跨主 SOC"
  }
  public var candidateDifference: CandidateDifference? {
    guard let submitted, let proposed, let code = proposed.llt?.code,
          let original = submitted.submittedLLT ?? submitted.llt?.code, original != code else { return nil }
    if let old = submitted.soc?.code, let new = proposed.soc?.code, old != new { return .soc }
    if let old = submitted.submittedPT ?? submitted.pt?.code, let new = proposed.pt?.code, old != new { return .pt }
    return .llt
  }
  public var reviewStatus: ReviewStatus? {
    if coding?.status == .query { return .query }
    if effective != nil { return .resolved }
    guard let submitted else { return nil }
    if submitted.risk != .ok || candidateDifference != nil { return .needsReview }
    guard let code = submitted.submittedLLT ?? submitted.llt?.code, proposed?.llt?.code == code else { return .needsReview }
    return .consistent
  }
  public var reviewRisk: CodingRisk {
    guard let risk = submitted?.risk else { return .ok }
    return risk == .ok && reviewStatus == .needsReview ? .p2 : risk
  }
  public func value(for key: String) -> String {
    if key == "findings" { return findings.map(\.reason).joined(separator:"、") }
    if key == "findings.risk" { return submitted == nil ? "" : reviewRisk.rawValue }
    let parts = key.components(separatedBy:".")
    guard parts.count == 2, let index = SheetTableModel.codeKeys.firstIndex(of:parts[1]) else { return "" }
    if parts[0] == "submitted" {
      return submitted?.submittedFields[parts[1]] ?? ""
    }
    guard let row = parts[0] == "proposed" ? proposed : parts[0] == "effective" ? effective : nil,
          let name = index < 2 ? row.llt : index < 4 ? row.pt : row.soc else { return "" }
    return index % 2 == 0 ? String(name.code) : name.primary
  }
}
public struct ColumnFilterSpec: Sendable {
  public static let blank = "\u{0}blank"
  public let columnKey: String
  public var selectedValues: Set<String>
  public var containsText: String?
  public init(columnKey: String, selectedValues: Set<String> = [], containsText: String? = nil) {
    self.columnKey = columnKey
    self.selectedValues = selectedValues
    self.containsText = containsText
  }
}
public enum SheetSort: Sendable {
  case original
  case ascending(String)
  case descending(String)
}
public struct FacetQueryResult: Sendable {
  public let values: [(value: String, count: Int)]
}

private struct ColumnIndex: Sendable {
  let values: [String], ranks: [Int], lower: [String]
  init(_ cells: [String]) {
    let unique = Set(cells).subtracting([""])
    let numbers = Dictionary(
      uniqueKeysWithValues: unique.compactMap { s -> (String, Double)? in
        guard !(s.count > 1 && s.first == "0" && !s.hasPrefix("0.")), let n = Double(s), n.isFinite
        else { return nil }
        return (s, n)
      })
    // Numeric Excel dates are normalized by WorksheetXML using the workbook's
    // date system. Compare ISO timestamps as instants, including any UTC offset.
    let iso = ISO8601DateFormatter()
    let dates = Dictionary(uniqueKeysWithValues: unique.compactMap { s -> (String,Date)? in
      guard s.utf8.count >= 10, s.utf8.prefix(4).allSatisfy({ (48...57).contains($0) }),
            s.dropFirst(4).first == "-" else { return nil }
      let text = s.utf8.count == 10 ? s+"T00:00:00Z" : s
      return iso.date(from:text).map { (s,$0) }
    })
    let ordered = unique.sorted { a, b in
      switch (dates[a],dates[b]) {
      case (let x?,let y?) where x != y: return x < y
      case (_?,nil): return true
      case (nil,_?): return false
      default: break
      }
      switch (numbers[a], numbers[b]) {
      case (let x?, let y?) where x != y: return x < y
      case (_?, nil): return true
      case (nil, _?): return false
      default: return a.localizedStandardCompare(b) == .orderedAscending
      }
    }
    let map = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1, $0) })
    ranks = cells.map { map[$0] ?? ordered.count }
    values = ordered + [ColumnFilterSpec.blank]
    lower = ordered.map { $0.lowercased() } + [""]
  }
}

public struct SheetTableModel: Sendable {
  public let sheetName: String, originalOrderIndex: Int, columns: [SheetColumnSpec],
    headerRows: [Int]
  public internal(set) var targetColumnIndex: Int?
  public internal(set) var rows: [SheetRowHandle]
  var part: String?
  private var index = [String: ColumnIndex]()
  init(
    name: String, order: Int, columns: [SheetColumnSpec], headerRows: [Int], rows: [SheetRowHandle],
    part: String? = nil
  ) {
    sheetName = name
    originalOrderIndex = order
    self.columns = columns
    self.headerRows = headerRows
    self.rows = rows
    self.part = part
    for column in columns where !column.isSensitive {
      index[column.key] = ColumnIndex(rows.map { $0.cells[column.index] })
    }
  }
  public static let codeKeys = ["lltCode", "lltName", "ptCode", "ptName", "socCode", "socName"]
  public static let reviewKeys = ["submitted","proposed","effective"].flatMap { prefix in
    codeKeys.map { prefix + "." + $0 }
  } + ["findings","findings.risk"]
  mutating func indexCoding() {
    if rows.contains(where:{ $0.submitted != nil }) {
      for key in Self.reviewKeys { index[key] = ColumnIndex(rows.map { $0.value(for:key) }) }
    }
    for (i, key) in Self.codeKeys.enumerated() {
      index[key] = ColumnIndex(
        rows.map { row in
          guard let c = row.coding, let name = (i < 2 ? c.llt : i < 4 ? c.pt : c.soc) else {
            return ""
          }
          return i % 2 == 0 ? String(name.code) : name.primary
        })
    }
    index["status"] = ColumnIndex(rows.map { $0.coding?.status.rawValue ?? "" })
    index["term"] = ColumnIndex(rows.map { $0.coding?.rawTerm ?? "" })
  }
  public func rowIndices(
    filters: [ColumnFilterSpec] = [], sort: SheetSort = .original,
    buckets: Set<CodingTriageBucket> = [], search: String = "", termID: String? = nil
  ) -> [Int] {
    var result = Array(rows.indices)
    if !buckets.isEmpty {
      result.removeAll { !(rows[$0].coding.map { buckets.contains($0.triage) } ?? false) }
    }
    for f in filters {
      guard let col = index[f.columnKey] else { return [] }
      let text = f.containsText?.lowercased() ?? ""
      let keep = col.values.indices.map { i in
        (f.selectedValues.isEmpty || f.selectedValues.contains(col.values[i]))
          && (text.isEmpty || col.lower[i].contains(text))
      }
      result.removeAll { !keep[col.ranks[$0]] }
    }
    if let termID { result.removeAll { rows[$0].coding?.id != termID } }
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if !query.isEmpty {
      result.removeAll { i in
        let row = rows[i]
        if let c = row.coding {
          if c.rawTerm.lowercased().contains(query) { return false }
          if [c.llt, c.pt, c.soc].compactMap({ $0 }).contains(where: {
            String($0.code).contains(query) || $0.primary.lowercased().contains(query)
              || $0.secondary.lowercased().contains(query)
          }) { return false }
        }
        return !row.cells.contains { $0.lowercased().contains(query) }
      }
    }
    let ascending: Bool
    let key: String
    switch sort {
    case .original: return result
    case .ascending(let k):
      key = k
      ascending = true
    case .descending(let k):
      key = k
      ascending = false
    }
    guard let col = index[key] else { return result }
    let blank = col.values.count - 1
    result.sort {
      let a = col.ranks[$0]
      let b = col.ranks[$1]
      if a == b { return $0 < $1 }
      return a != blank && (b == blank || (ascending ? a < b : a > b))
    }
    return result
  }
  public func facets(for key: String, filters: [ColumnFilterSpec] = [], buckets: Set<CodingTriageBucket> = [], search: String = "", termID: String? = nil) -> FacetQueryResult {
    guard let col = index[key] else { return .init(values: []) }
    var counts = [Int](repeating: 0, count: col.values.count)
    for i in rowIndices(filters: filters.filter { $0.columnKey != key }, buckets: buckets, search: search, termID: termID) {
      counts[col.ranks[i]] += 1
    }
    return .init(
      values: counts.indices.compactMap { counts[$0] > 0 ? (col.values[$0], counts[$0]) : nil })
  }
}

public struct SheetStore: Sendable {
  public let sheets: [SheetTableModel]
  init(_ parsed: [ParsedSheet], order: [String], terms: [ListingTerm]) throws {
    var lookup = [String: [Int: [Int: String]]]()
    for term in terms {
      for o in term.occurrences {
        lookup[o.sheet, default: [:]][o.row, default: [:]][o.column] = term.id
      }
    }
    sheets = try parsed.map { sheet in
      try Task.checkCancellation()
      let summary = sheet.summary
      let columns = summary.columns.map { c in
        SheetColumnSpec(
          index: c.index, title: c.displayName,
          tooltip: sheet.headers.map { $0.cells[c.index] ?? "" }.joined(separator: "\n"),
          oid: c.oid, isSensitive: c.isSensitive || ListingParser.isSensitiveHeader(c.displayName))
      }
      guard columns.count * sheet.rows.count <= 8_000_000 else {
        throw ListingError.limitExceeded("所选工作表过大，请拆分后导入。")
      }
      let map = lookup[summary.name] ?? [:]
      let rows = sheet.rows.map { row in
        SheetRowHandle(
          originalRowNumber: row.number,
          cells: columns.map { $0.isSensitive ? "" : row.cells[$0.index] ?? "" },
          termIDs: map[row.number] ?? [:])
      }
      return SheetTableModel(
        name: summary.name, order: order.firstIndex(of: summary.name) ?? 0, columns: columns,
        headerRows: summary.headerRows, rows: rows, part: sheet.part)
    }
  }
}

public enum RowOverrideScope: Sendable {
  case allMatchingInSheet(
    sheetName: String, termID: String, overwriteExistingExceptions: Bool = false)
  case singleRow(sheetName: String, originalRowNumber: Int)
}
public struct OccurrenceKey: Codable, Hashable, Sendable {
  public let sheet: String, column: Int, row: Int
  public init(sheet: String, column: Int, row: Int) {
    self.sheet = sheet
    self.column = column
    self.row = row
  }
  public init(_ o: ListingOccurrence) {
    sheet = o.sheet
    column = o.column
    row = o.row
  }
}
public struct ScopedDecision: Codable, Equatable, Sendable {
  public let key: OccurrenceKey, decision: CodingDecision, isException: Bool
  // A row exception can temporarily mask a sheet decision. Clearing it restores that decision.
  public internal(set) var inherited: CodingDecision? = nil
}
public struct EffectiveOccurrence: Sendable {
  public let occurrence: ListingOccurrence, row: CodingRowSummary, decision: CodingDecision,
    isException: Bool
}

public struct CodingRevision: Equatable, Sendable {
  public let sessionID: UUID, dictionary: DictionaryIdentity, revision: UInt64
}

public struct RowDecisionTarget: Sendable {
  public let key: OccurrenceKey, termID: String?
  public init(key: OccurrenceKey, termID: String?) {
    self.key = key
    self.termID = termID
  }
}

public struct RowEditResult: Sendable {
  public let changed: Int, skippedBlank: Int, preservedExceptions: Int
}
