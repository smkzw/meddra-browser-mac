import Foundation

public func sanitizedVerbatim(_ rawTerm: String) -> String {
  rawTerm.replacingOccurrences(
    of:
      #"(?i)[\w.%+-]+@[\w.-]+|(?:[A-Z]:[\\/]|/(?:Users|Volumes|private|tmp|home)/)[^\s，,；;]+|(?:护照(?:号码|号)?|证件(?:号码|号)?|电子信箱|电子邮件|邮箱|手机|联系方式|受试者首字母|患者首字母|姓名缩写|\b(?:passport|initials|e-?mail|tel|telephone|phone|mobile|patient[ _]?name|subject[ _]?name)\b|姓名|受试者(?:编号|号|编码|ID)|中心编号|SUBJID|USUBJID|SITEID|电话|身份证)[:：=\s]*[^，,;；\s]+|\b[A-Z]+[-_]?\d{3,}\b|\d{3,}[-_]\d{2,}|\d{7,}[xX]?"#,
    with: "…", options: .regularExpression)
}
private func label(_ level: String, _ term: CodingName?) -> String? {
  term.map { "\(level) \($0.primary) (\(String(format:"%08u",$0.code)))" }
}
public func formatTermSummary(term: MedDRATerm, path: HierarchyPath?) -> String {
  let p = path.flatMap { [$0.llt, $0.pt, $0.hlt, $0.hlgt, $0.soc].contains(term) ? $0 : nil }
  if term.level == .llt || term.level == .pt {
    return [
      label("PT", (term.level == .pt ? term : p?.pt).map(CodingName.init)),
      label("LLT", term.level == .llt ? CodingName(term) : nil),
      label("SOC", p.map { CodingName($0.soc) }),
    ].compactMap { $0 }.joined(separator: " · ")
  }
  let levels = p.map { [$0.hlt, $0.hlgt, $0.soc] } ?? [term]
  return levels.drop(while: { $0 != term }).compactMap {
    label(String(describing: $0.level).uppercased(), CodingName($0))
  }.joined(separator: " · ")
}
public func formatVerbatimAndCoding(
  verbatim: String, llt: CodingName?, pt: CodingName?, soc: CodingName?
) -> String {
  [sanitizedVerbatim(verbatim), label("LLT", llt), label("PT", pt), label("主 SOC", soc)].compactMap
  { $0 }.joined(separator: " · ")
}
public func formatVerbatimAndCoding(_ row: CodingRowSummary) -> String {
  formatVerbatimAndCoding(verbatim: row.rawTerm, llt: row.llt, pt: row.pt, soc: row.soc)
}
