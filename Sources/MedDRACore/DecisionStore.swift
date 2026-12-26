import Foundation

public struct SavedDecision: Codable, Equatable, Sendable, Identifiable {
    public let domain: CodingType, normalizedRawTerm: String, dictionaryVersion: String
    public let lltCode: UInt32, ptCode: UInt32, socCode: UInt32, rationale: String, updatedAt: Date
    public internal(set) var sourceSignature: String?
    public var id: String { dictionaryVersion + ":" + ListingTerm.key(normalizedRawTerm, domain) }
}

public actor DecisionStore {
    // A synchronous commit lets the session validate and persist without actor re-entry.
    private static let commitLock = NSLock()
    private nonisolated var lock: NSLock { Self.commitLock }
    private nonisolated let fallback: DecisionStore?
    private nonisolated let bound: DictionaryIdentity?
    private nonisolated let file: URL
    public init(file: URL = URL.applicationSupportDirectory.appending(path: "MedDRABrowser/decisions.json")) {
        self.file = file.standardizedFileURL
        fallback = nil
        bound = nil
    }
    init(file: URL, fallback: DecisionStore, dictionary: DictionaryIdentity) {
        bound = dictionary
        self.file = file
        self.fallback = fallback
    }

    private nonisolated func decode(_ data: Data) throws -> [String: SavedDecision] {
        let rows = try JSONDecoder().decode([SavedDecision].self, from: data)
        var result = [String: SavedDecision]()
        for row in rows {
            if let bound, bound.version != row.dictionaryVersion || bound.sourceSignature != row.sourceSignature {
                throw CodingError.invalidDecision("决策与项目绑定的词典不一致，请核对版本及来源。")
            }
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
        try PrivateFile.check(file)
        return FileManager.default.fileExists(atPath: file.path) ? try decode(PrivateFile.read(file)) : [:]
    }
    private nonisolated func persist(_ rows: [String: SavedDecision]) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let backup = file.appendingPathExtension("pre-v25")
        if fallback == nil && FileManager.default.fileExists(atPath:file.path) &&
            !FileManager.default.fileExists(atPath:backup.path) {
            let original = try PrivateFile.read(file)
            _ = try decode(original)
            try PrivateFile.replace(original,at:backup,exclusive:true)
            guard try PrivateFile.read(backup) == original else { throw PrivateFile.invalid }
        }
        let data = try JSONEncoder().encode(Array(rows.values))
        _ = try decode(data)
        try PrivateFile.replace(data,at:file)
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
    public func lookup(for dictionary: DictionaryIdentity) throws -> DecisionLookup {
        try lock.withLock {
            if let bound, let reason = CodingSession.lockReason(bound:bound,current:dictionary) {
                throw CodingError.versionLocked(reason)
            }
            var snapshot = DecisionLookup()
            for row in try (fallback?.read() ?? [:]).values { snapshot.add(row, dictionary:dictionary, project:false) }
            for row in try read().values { snapshot.add(row, dictionary:dictionary, project:fallback != nil) }
            return snapshot
        }
    }
    func incompatibleKeys(for dictionary: DictionaryIdentity) throws -> Set<String> { try lookup(for:dictionary).incompatible }
    func index(for dictionary: DictionaryIdentity) throws -> [String:SavedDecision] { try lookup(for:dictionary).matches }

    public func promoteDecisionToGlobal(_ proposed: SavedDecision, replacing expected: SavedDecision? = nil,
                                        reader: Mdx2Reader) throws -> Promotion {
        try lock.withLock {
            guard let global = fallback, try read()[proposed.id] == proposed,
                  proposed.sourceSignature == reader.sourceSignature, proposed.dictionaryVersion == reader.dictionaryVersion,
                  try CodingSession.validatedCodes(llt:proposed.lltCode,pt:proposed.ptCode,reader:reader).2.code == proposed.socCode
            else { throw CodingError.superseded }
            var all = try global.read()
            if let current = all[proposed.id], current != proposed, expected != current {
                return .conflict(existing:current, proposed:proposed)
            }
            if let expected, expected != all[proposed.id] { throw CodingError.superseded }
            all[proposed.id] = proposed
            try global.persist(all)
            return .saved
        }
    }
}

public enum Promotion: Sendable {
    case saved
    case conflict(existing: SavedDecision, proposed: SavedDecision)
}

public struct DecisionLookup: Sendable {
    public private(set) var matches = [String:SavedDecision]()
    public private(set) var projectKeys = Set<String>(), incompatible = Set<String>()
    fileprivate mutating func add(_ row: SavedDecision, dictionary: DictionaryIdentity, project: Bool) {
        let key = ListingTerm.key(row.normalizedRawTerm,row.domain)
        guard row.dictionaryVersion == dictionary.version, row.sourceSignature == dictionary.sourceSignature else {
            incompatible.insert(key)
            return
        }
        matches[key] = row
        if project { projectKeys.insert(key) }
    }
}
