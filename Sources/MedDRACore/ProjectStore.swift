import Foundation
import Darwin

public enum WorkbenchMode: String, Codable, Sendable { case coding, review }

public struct StudyProject: Codable, Sendable, Identifiable {
    public let id: UUID, createdAt: Date
    public var studyCode, name, indication, phaseNotes, codingPolicy: String
    public var boundDictionaryEdition, boundDictionarySignature: String
    public var archived = false
    public fileprivate(set) var updatedAt: Date, revision = 0
    public var dictionary: DictionaryIdentity {
        .init(version: boundDictionaryEdition, sourceSignature: boundDictionarySignature)
    }

    public init(studyCode: String, name: String, dictionary: DictionaryIdentity,
                indication: String = "", phaseNotes: String = "", codingPolicy: String = "") {
        id = UUID()
        createdAt = Date()
        updatedAt = createdAt
        self.studyCode = studyCode
        self.name = name
        self.indication = indication
        self.phaseNotes = phaseNotes
        self.codingPolicy = codingPolicy
        boundDictionaryEdition = dictionary.version
        boundDictionarySignature = dictionary.sourceSignature
    }
}

public struct BatchStats: Codable, Sendable {
    public var rows = 0, positions = 0, uniqueTerms = 0, confirmed = 0, modified = 0, queries = 0
    public var matched = 0, suggestions = 0, pending = 0
}

public struct ExportReceipt: Codable, Sendable, Identifiable {
    public let id: UUID, date: Date, revision: Int, dictionary: DictionaryIdentity
    public let kind, filename, sha256: String
    public let targets: [String:Int], codedRows, blankRows: Int

    public init(excel: ExcelExportReceipt, batch: StudyBatchRecord, targets: [String:Int]) throws {
        id = UUID()
        date = Date()
        revision = batch.revision
        dictionary = batch.dictionary
        kind = batch.mode == .review ? "审核 Excel" : "编码 Excel"
        filename = excel.url.lastPathComponent
        sha256 = WorkbookSource.hash(try Data(contentsOf: excel.url, options: .mappedIfSafe))
        self.targets = targets
        codedRows = excel.codedRows
        blankRows = excel.blankRows
    }
}

public struct StudyQueryRecord: Codable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case open, answered, resolved, reopened }
    public struct Event: Codable, Sendable {
        public let at: Date, status: Status, note: String
    }
    public let id: UUID, batchID: UUID, sheetName: String, originalRowNumber, columnIndex: Int
    public let domain: CodingType
    public internal(set) var events: [Event]
    public var status: Status { events.last?.status ?? .open }
    public var key: OccurrenceKey { .init(sheet: sheetName, column: columnIndex, row: originalRowNumber) }
}

public struct StudyBatchRecord: Codable, Sendable, Identifiable {
    public let id, projectID: UUID, cutDate, importedAt: Date
    public let label, sourceFilename, sourceSHA256: String
    public let dictionary: DictionaryIdentity, mode: WorkbenchMode
    public let columns: [ColumnOverride], groups: [ColumnReference:[Int]]
    public let baselineBatchID: UUID?, baselineRevision: Int?
    public let revision: Int, draftRef, reviewRef, draftHash, reviewHash: String
    public let stats: BatchStats
    public fileprivate(set) var exports: [ExportReceipt]
}

public struct ReviewSupplement: Codable, Sendable {
    public let batchID: UUID, revision: Int, draftHash: String, dictionary: DictionaryIdentity
    public let queries: [StudyQueryRecord]
    let submitted: [AuditRow], unlinked: [ReviewRowID:AuditResolution]
}

public struct BatchCheckpoint: Sendable {
    public let batchID: UUID, editRevision: UInt64, dictionary: DictionaryIdentity
    let draft: Data, mode: WorkbenchMode, stats: BatchStats, groups: [ColumnReference:[Int]]
    let submitted: [AuditRow], unlinked: [ReviewRowID:AuditResolution], queries: [StudyQueryRecord]
}

// Commit only after a private same-volume staging file has been read back.
enum PrivateFile {
    static let invalid = CodingError.invalidDraft("项目文件不完整或与当前批次不符，请核对保存版本。")
    static func check(_ url: URL) throws {
        guard url.standardizedFileURL.resolvingSymlinksInPath().path == url.standardizedFileURL.path else { throw invalid }
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil { throw invalid }
    }
    static func directory(_ url: URL) throws {
        try check(url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
    }
    static func read(_ url: URL) throws -> Data {
        try check(url)
        let info = try url.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey])
        guard info.isRegularFile == true, (info.fileSize ?? Int.max) <= 128 * 1024 * 1024 else { throw invalid }
        return try Data(contentsOf: url)
    }
    static func replace(_ data: Data, at url: URL, exclusive: Bool = false) throws {
        try check(url)
        let temp = url.deletingLastPathComponent().appending(path: UUID().uuidString)
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); try? FileManager.default.removeItem(at: temp) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
        guard try read(temp) == data else { throw invalid }
        try Task.checkCancellation()
        guard renamex_np(temp.path, url.path, exclusive ? UInt32(RENAME_EXCL) : 0) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

public actor ProjectStore {
    private let root: URL
    private let fm = FileManager.default
    public init(root: URL = URL.applicationSupportDirectory.appending(path: "MedDRABrowser/projects")) {
        self.root = root.standardizedFileURL
    }
    private func folder(_ id: UUID) -> URL { root.appending(path: id.uuidString) }
    private func batches(_ id: UUID) -> URL { folder(id).appending(path: "batches") }
    private func ids(_ url: URL) throws -> [UUID] {
        try PrivateFile.check(url)
        guard fm.fileExists(atPath:url.path) else { return [] }
        return try fm.contentsOfDirectory(atPath:url.path).compactMap(UUID.init(uuidString:))
    }
    private func locked<T>(_ id: UUID, _ work: () throws -> T) throws -> T {
        let url = folder(id)
        try PrivateFile.directory(url)
        let fd = Darwin.open(url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw PrivateFile.invalid }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw PrivateFile.invalid }
        defer { flock(fd, LOCK_UN) }
        return try work()
    }
    private func project(_ id: UUID) throws -> StudyProject {
        let value = try JSONDecoder().decode(StudyProject.self, from: PrivateFile.read(folder(id).appending(path:"project.json")))
        guard value.id == id else { throw PrivateFile.invalid }
        return value
    }
    public func projects() throws -> [StudyProject] {
        try ids(root).filter { fm.fileExists(atPath:folder($0).appending(path:"project.json").path) }
            .map(project).sorted { $0.updatedAt > $1.updatedAt }
    }
    @discardableResult
    public func saveProject(_ value: StudyProject, expectedRevision: Int) throws -> StudyProject {
        try locked(value.id) {
            let url = folder(value.id).appending(path:"project.json")
            let current = fm.fileExists(atPath:url.path) ? try project(value.id).revision : 0
            guard expectedRevision == current, value.revision == current else { throw CodingError.superseded }
            guard !value.studyCode.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                throw CodingError.invalidDecision("请填写研究编号。")
            }
            try validate(value.dictionary)
            var updated = value
            updated.updatedAt = Date()
            updated.revision += 1
            try PrivateFile.replace(JSONEncoder().encode(updated), at:url)
            return updated
        }
    }
    private func validate(_ dictionary: DictionaryIdentity) throws {
        guard dictionary.version.range(of:#"^[0-9]{1,3}\.[0-9]{1,2}$"#,options:.regularExpression) != nil,
              dictionary.sourceSignature.range(of:#"^[0-9a-fA-F]{64}$"#,options:.regularExpression) != nil
        else { throw PrivateFile.invalid }
    }
    public func decisions(for id: UUID, dictionary: DictionaryIdentity, global: DecisionStore) throws -> DecisionStore {
        try validate(dictionary)
        let study = try project(id)
        guard !study.archived, study.dictionary == dictionary else { throw PrivateFile.invalid }
        let dir = folder(id).appending(path:"decisions")
        try PrivateFile.check(dir)
        return DecisionStore(file:dir.appending(path:"\(dictionary.version)-\(dictionary.sourceSignature).json"),fallback:global,dictionary:dictionary)
    }
    private func record(_ projectID: UUID, _ id: UUID, revision: Int? = nil) throws -> StudyBatchRecord {
        let file = revision.map { "record-\($0).json" } ?? "record.json"
        let url = batches(projectID).appending(path:id.uuidString).appending(path:file)
        let record = try JSONDecoder().decode(StudyBatchRecord.self,from:PrivateFile.read(url))
        guard record.id == id, record.projectID == projectID, record.revision > 0, revision == nil || revision == record.revision,
              record.draftRef == "draft-\(record.revision).json", record.reviewRef == "review-\(record.revision).json"
        else { throw PrivateFile.invalid }
        return record
    }
    public func records(for projectID: UUID) throws -> [StudyBatchRecord] {
        let dir = batches(projectID)
        return try ids(dir).filter { fm.fileExists(atPath:dir.appending(path:$0.uuidString).appending(path:"record.json").path) }
            .map { try record(projectID,$0) }
            .sorted { $0.cutDate == $1.cutDate ? $0.importedAt > $1.importedAt : $0.cutDate > $1.cutDate }
    }
    public func recommendedBaseline(for projectID: UUID, before cut: Date, excluding id: UUID,
                                    dictionary: DictionaryIdentity) throws -> StudyBatchRecord? {
        try records(for:projectID).first {
            $0.id != id && $0.dictionary == dictionary && $0.cutDate <= cut && $0.stats.confirmed + $0.stats.modified > 0
        }
    }
    private func decode(_ data: Data, _ dictionary: DictionaryIdentity) throws -> DraftPack {
        guard case .ready(let pack) = try DraftPack.decodeDraftPack(data,currentRelease:dictionary.version,
                                                                   currentSignature:dictionary.sourceSignature)
        else { throw PrivateFile.invalid }
        return pack
    }
    private func read(_ record: StudyBatchRecord) throws -> (DraftPack,ReviewSupplement) {
        let dir = batches(record.projectID).appending(path:record.id.uuidString)
        let draft = try PrivateFile.read(dir.appending(path:record.draftRef))
        let supplement = try PrivateFile.read(dir.appending(path:record.reviewRef))
        guard WorkbookSource.hash(draft) == record.draftHash, WorkbookSource.hash(supplement) == record.reviewHash
        else { throw PrivateFile.invalid }
        let pack = try decode(draft,record.dictionary)
        let review = try JSONDecoder().decode(ReviewSupplement.self,from:supplement)
        guard review.batchID == record.id, review.revision == record.revision, review.dictionary == record.dictionary,
              review.draftHash == record.draftHash, pack.fingerprint == record.sourceSHA256,
              pack.columnOverrides == record.columns, review.queries.allSatisfy({ $0.batchID == record.id }),
              review.submitted.allSatisfy({ $0.id.batch == record.id }) else { throw PrivateFile.invalid }
        return (pack,review)
    }
    public func open(_ batch: StudyBatchRecord, reader: Mdx2Reader) throws -> CodingSession {
        let current = try record(batch.projectID,batch.id)
        guard current.revision == batch.revision else { throw CodingError.superseded }
        let (draft,review) = try read(current)
        return try CodingSession(draft:draft,reader:reader,batch:current,supplement:review)
    }
    public func baseline(_ batch: StudyBatchRecord, dictionary: DictionaryIdentity) throws -> CodingBaseline {
        let current = try record(batch.projectID,batch.id)
        guard current.revision == batch.revision, current.dictionary == dictionary else { throw CodingError.superseded }
        _ = try read(current)
        let url = batches(batch.projectID).appending(path:batch.id.uuidString).appending(path:current.draftRef)
        return try CodingBaseline.load(from:url,projectLabel:current.label)
    }
    public func savedBaseline(for batch:StudyBatchRecord) throws -> CodingBaseline? {
        let current = try record(batch.projectID,batch.id)
        guard batch.revision == current.revision else { throw CodingError.superseded }
        guard let id = current.baselineBatchID, let revision = current.baselineRevision else { return nil }
        let latest = try record(current.projectID,id)
        let pinned = latest.revision == revision ? latest : try record(current.projectID,id,revision:revision)
        guard pinned.id != current.id, pinned.dictionary == current.dictionary else { throw PrivateFile.invalid }
        _ = try read(pinned)
        let url = batches(current.projectID).appending(path:id.uuidString).appending(path:pinned.draftRef)
        return try CodingBaseline.load(from:url,projectLabel:pinned.label)
    }
    public func queries(for projectID: UUID) throws -> [StudyQueryRecord] {
        try records(for:projectID).flatMap { try read($0).1.queries }
    }

    @discardableResult
    public func saveBatch(_ snapshot: BatchCheckpoint, to projectID: UUID, expectedRevision: Int,
                          cutDate: Date = Date(), label: String = "", baseline: StudyBatchRecord? = nil,
                          receipt: ExportReceipt? = nil) throws -> StudyBatchRecord {
        try locked(projectID) {
            let study = try project(projectID)
            let id = snapshot.batchID, dir = batches(projectID).appending(path:id.uuidString)
            let pointer = dir.appending(path:"record.json")
            let old = fm.fileExists(atPath:pointer.path) ? try record(projectID,id) : nil
            guard (old?.revision ?? 0) == expectedRevision else { throw CodingError.superseded }
            guard !study.archived, (old?.dictionary ?? study.dictionary) == snapshot.dictionary else { throw PrivateFile.invalid }
            let pack = try decode(snapshot.draft,snapshot.dictionary)
            guard let fingerprint = pack.fingerprint, old == nil || old?.sourceSHA256 == fingerprint else { throw PrivateFile.invalid }
            if let old { _ = try read(old) }
            let day = old?.cutDate ?? Calendar.current.startOfDay(for:cutDate)
            let existing = try records(for:projectID)
            if let baseline {
                guard baseline.id != id, baseline.projectID == projectID, baseline.cutDate <= day,
                      baseline.dictionary == snapshot.dictionary, existing.contains(where:{
                          $0.id == baseline.id && $0.revision == baseline.revision
                      }) else { throw CodingError.superseded }
            }
            let rev = expectedRevision + 1
            let number = existing.filter { $0.cutDate == day }.count + 1
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier:"en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            guard label.utf8.count <= 1024, !label.contains("/"), !label.contains("\\") else {
                throw CodingError.invalidDecision("批次名称过长或含路径分隔符。")
            }
            let title = label.isEmpty ? "\(formatter.string(from:day)) 切库 #\(number)" : label
            let hash = WorkbookSource.hash(snapshot.draft)
            let review = ReviewSupplement(batchID:id,revision:rev,draftHash:hash,dictionary:snapshot.dictionary,
                queries:snapshot.queries,submitted:snapshot.submitted,unlinked:snapshot.unlinked)
            let data = try JSONEncoder().encode(review)
            var next = StudyBatchRecord(id:id,projectID:projectID,cutDate:day,importedAt:old?.importedAt ?? Date(),
                label:old?.label ?? title,sourceFilename:pack.sourceFilename,sourceSHA256:fingerprint,
                dictionary:snapshot.dictionary,mode:snapshot.mode,columns:pack.columnOverrides,groups:snapshot.groups,
                baselineBatchID:baseline?.id ?? old?.baselineBatchID,baselineRevision:baseline?.revision ?? old?.baselineRevision,
                revision:rev,draftRef:"draft-\(rev).json",reviewRef:"review-\(rev).json",draftHash:hash,
                reviewHash:WorkbookSource.hash(data),stats:snapshot.stats,exports:old?.exports ?? [])
            if let receipt {
                guard receipt.revision == expectedRevision, receipt.dictionary == snapshot.dictionary else { throw CodingError.superseded }
                next.exports.append(receipt)
            }
            try PrivateFile.directory(dir)
            try PrivateFile.replace(snapshot.draft,at:dir.appending(path:next.draftRef))
            try PrivateFile.replace(data,at:dir.appending(path:next.reviewRef))
            _ = try read(next)
            if let old {
                try PrivateFile.replace(JSONEncoder().encode(old),at:dir.appending(path:"record-\(old.revision).json"))
            }
            try PrivateFile.replace(JSONEncoder().encode(next),at:pointer)
            return next
        }
    }
}
