import Foundation

public struct QuickCoding: Sendable {
    public let session: CodingSession
    private let order: [String]

    public init(_ text: String, domain: CodingType = .ae, reader: Mdx2Reader) throws {
        var keys = [String]()
        var terms = [String: (String, CodingType)]()
        var positions = [String: [ListingOccurrence]]()
        var domains = [CodingType: Int]()
        var order = [String]()
        for (i, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let cells = line.split(separator: "\t", omittingEmptySubsequences: false)
            let raw = cells[0].trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty else { continue }
            let type: CodingType
            if cells.count == 1 {
                type = domain
            } else if cells.count == 2,
                let d = CodingType(rawValue: cells[1].trimmingCharacters(in: .whitespaces).uppercased())
            {
                type = d
            } else {
                throw ListingError.invalidColumn("第 \(i+1) 行请按原话、分类两列粘贴")
            }
            if domains[type] == nil { domains[type] = domains.count }
            let id = ListingTerm.key(raw, type)
            if terms[id] == nil {
                keys.append(id)
                terms[id] = (raw, type)
            }
            order.append(id)
            positions[id, default: []].append(
                .init(sheet: "快捷编码", column: domains[type]!, row: i + 1, metadata: [], sourceDomain: type.rawValue))
        }
        let extraction = ListingExtraction(
            sourceFilename: "快捷编码.tsv",
            columnOverrides: domains.map { .init(sheetName: "快捷编码", columnIndex: $0.value, codingType: $0.key) },
            selectedMetaColumns: [],
            terms: keys.map { .init(id: $0, rawTerm: terms[$0]!.0, codingType: terms[$0]!.1, occurrences: positions[$0]!) })
        self.order = order
        session = try CodingSession(listing: extraction, reader: reader)
    }

    public func run(store: DecisionStore? = nil, client: LLMClient? = nil,
                    pipeline: TwoStageCodingOrchestrator? = nil) async throws -> [CodingRowSummary] {
        try await session.suggestBatch(store: store, client: client, pipeline: pipeline)
        return await rows()
    }
    public func rows() async -> [CodingRowSummary] {
        let index = Dictionary(uniqueKeysWithValues: await session.summaries(scope: .all).map { ($0.id, $0) })
        return order.compactMap { index[$0] }
    }
    public func tsv() async -> String {
        await rows().map { row in
            var cells = [row.rawTerm, row.domain.rawValue, row.status.rawValue]
            for name in [row.llt, row.pt, row.soc] {
                if let name, row.status.exportable {
                    cells += [String(name.code), name.primary, name.secondary]
                } else {
                    cells += ["", "", ""]
                }
            }
            return cells.map {
                CSVExporter.neutralized(
                    $0.components(separatedBy: .newlines.union(.init(charactersIn: "\t"))).joined(separator: " "))
            }.joined(separator: "\t")
        }.joined(separator: "\r\n")
    }
}
