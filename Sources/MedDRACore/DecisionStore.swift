import Foundation

public struct SavedDecision: Codable, Equatable, Sendable, Identifiable {
    public let domain: CodingType, normalizedRawTerm: String, dictionaryVersion: String
    public let lltCode: UInt32, ptCode: UInt32, socCode: UInt32, rationale: String, updatedAt: Date
    public internal(set) var sourceSignature: String?
    public var id: String { dictionaryVersion + ":" + ListingTerm.key(normalizedRawTerm, domain) + (sourceSignature.map { ":" + $0 } ?? "") }
}

public struct DecisionConflict: LocalizedError, Sendable {
    public let existing, proposed: SavedDecision
    public var errorDescription: String? { "全局决策库已有不同编码，请对比确认后再保存。" }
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
        try commit(row)
        return row
    }

    // The comparison and replace must share the same process-wide commit lock.
    private nonisolated func commit(_ row:SavedDecision, replacing expected:SavedDecision? = nil) throws {
        if let bound, bound.version != row.dictionaryVersion || bound.sourceSignature != row.sourceSignature {
            throw CodingError.superseded
        }
        var all = try read()
        if fallback == nil, let current = all[row.id], current != expected,
           expected != nil || current.lltCode != row.lltCode || current.ptCode != row.ptCode || current.socCode != row.socCode {
            throw DecisionConflict(existing:current,proposed:row)
        }
        if let expected, all[row.id] != expected { throw CodingError.superseded }
        try Task.checkCancellation()
        all[row.id] = row
        try persist(all)
    }

    public func saveComparing(domain:CodingType, rawTerm:String, lltCode:UInt32, rationale:String,
                               reader:Mdx2Reader) throws -> Promotion {
        do {
            try saveValidated(domain:domain,rawTerm:rawTerm,lltCode:lltCode,rationale:rationale,reader:reader)
            return .saved
        } catch let conflict as DecisionConflict {
            return .conflict(existing:conflict.existing,proposed:conflict.proposed)
        }
    }

    public func confirmGlobal(_ proposed:SavedDecision, replacing expected:SavedDecision, reader:Mdx2Reader) throws -> Promotion {
        try lock.withLock {
            guard fallback == nil, proposed.id == expected.id,
                  proposed.sourceSignature == reader.sourceSignature, proposed.dictionaryVersion == reader.dictionaryVersion,
                  try CodingSession.validatedCodes(llt:proposed.lltCode,pt:proposed.ptCode,reader:reader).2.code == proposed.socCode
            else { throw CodingError.superseded }
            do { try commit(proposed,replacing:expected); return .saved }
            catch let conflict as DecisionConflict { return .conflict(existing:conflict.existing,proposed:proposed) }
        }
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
        let merged = try read().merging(incoming) { old, new in
            if fallback == nil, old.lltCode != new.lltCode || old.ptCode != new.ptCode || old.socCode != new.socCode {
                throw DecisionConflict(existing:old,proposed:new)
            }
            return old.updatedAt > new.updatedAt ? old : new
        }
        try persist(merged)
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
            do { try global.commit(proposed,replacing:expected); return .saved }
            catch let conflict as DecisionConflict { return .conflict(existing:conflict.existing,proposed:proposed) }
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
            if matches[key] == nil { incompatible.insert(key) }
            return
        }
        incompatible.remove(key)
        matches[key] = row
        if project { projectKeys.insert(key) }
    }
}
