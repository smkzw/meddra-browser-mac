import Foundation

public struct SavedDecision: Codable, Equatable, Sendable, Identifiable {
    public let domain: CodingType, normalizedRawTerm: String, dictionaryVersion: String
    public let lltCode: UInt32, ptCode: UInt32, socCode: UInt32, rationale: String, updatedAt: Date
    public internal(set) var sourceSignature: String?
    public var id: String { dictionaryVersion + ":" + ListingTerm.key(normalizedRawTerm, domain) }
}

public actor DecisionStore {
    // A synchronous commit lets the session validate and persist without actor re-entry.
    private nonisolated let lock = NSLock()
    private nonisolated let file: URL
    public init(file: URL = URL.applicationSupportDirectory.appending(path: "MedDRABrowser/decisions.json")) {
        self.file = file
    }

    private nonisolated func decode(_ data: Data) throws -> [String: SavedDecision] {
        let rows = try JSONDecoder().decode([SavedDecision].self, from: data)
        var result = [String: SavedDecision]()
        for row in rows {
            guard !row.normalizedRawTerm.isEmpty,
                ClinicalLinguistics.normalize(row.normalizedRawTerm) == row.normalizedRawTerm,
                row.dictionaryVersion.range(of: #"^[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
                [row.lltCode, row.ptCode, row.socCode].allSatisfy({ String($0).count == 8 }), result[row.id] == nil
            else { throw CodingError.invalidDecision("决策库格式错误或记录重复") }
            result[row.id] = row
        }
        return result
    }
    private nonisolated func read() throws -> [String: SavedDecision] {
        return FileManager.default.fileExists(atPath: file.path) ? try decode(Data(contentsOf: file)) : [:]
    }
    private nonisolated func persist(_ rows: [String: SavedDecision]) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(Array(rows.values)).write(to: file, options: .atomic)
    }
    public func list(text: String = "", domain: CodingType? = nil, version: String? = nil) throws -> [SavedDecision] {
        lock.lock(); defer { lock.unlock() }
        return try read().values.filter {
            (domain == nil || $0.domain == domain) && (version == nil || $0.dictionaryVersion == version)
                && (text.isEmpty || $0.normalizedRawTerm.localizedCaseInsensitiveContains(text)
                    || $0.rationale.localizedCaseInsensitiveContains(text) || String($0.lltCode).contains(text))
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
    @discardableResult
    public func save(domain: CodingType, rawTerm: String, lltCode: UInt32, rationale: String, reader: Mdx2Reader) throws
        -> SavedDecision
    {
        try saveValidated(domain: domain, rawTerm: rawTerm, lltCode: lltCode, rationale: rationale, reader: reader)
    }
    @discardableResult
    nonisolated func saveValidated(domain: CodingType, rawTerm: String, lltCode: UInt32, rationale: String,
                                  reader: Mdx2Reader) throws -> SavedDecision {
        lock.lock(); defer { lock.unlock() }
        try Task.checkCancellation()
        let (_, pt, soc) = try CodingSession.validatedCodes(llt: lltCode, pt: nil, reader: reader)
        let raw = ClinicalLinguistics.normalize(rawTerm)
        guard !raw.isEmpty else { throw CodingError.invalidTerm }
        let row = SavedDecision(
            domain: domain, normalizedRawTerm: raw, dictionaryVersion: reader.dictionaryVersion,
            lltCode: lltCode, ptCode: pt.code, socCode: soc.code, rationale: rationale, updatedAt: Date(), sourceSignature: DictionaryIdentity(reader:reader).sourceSignature)
        var all = try read()
        all[row.id] = row
        try persist(all)
        return row
    }
    public func delete(id: String) throws {
        lock.lock(); defer { lock.unlock() }
        var all = try read()
        all.removeValue(forKey: id)
        try persist(all)
    }
    public func exportJSON() throws -> Data { try JSONEncoder().encode(list()) }
    public func importJSON(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        let incoming = try decode(data)
        try persist(read().merging(incoming) { old, new in old.updatedAt > new.updatedAt ? old : new })
    }
    func incompatibleKeys(for dictionary: DictionaryIdentity) throws -> Set<String> {
        Set(try list().compactMap { d in
            guard d.dictionaryVersion != dictionary.version || d.sourceSignature != dictionary.sourceSignature else { return nil }
            return ListingTerm.key(d.normalizedRawTerm,d.domain)
        })
    }
    func index(for dictionary: DictionaryIdentity) throws -> [String: SavedDecision] {
        var result = [String: SavedDecision]()
        for d in try list() {
            let key = ListingTerm.key(d.normalizedRawTerm, d.domain)
            if d.dictionaryVersion == dictionary.version && d.sourceSignature == dictionary.sourceSignature { result[key] = d }
        }
        return result
    }
}
