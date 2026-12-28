import Foundation
import MedDRACore

enum SessionKind { case coding, audit }

struct RecentSessionFile: Identifiable {
  enum Session {
    case coding(CodingSession)
    case audit(AuditEngine)
  }
  struct ViewState {
    var domain: CodingType?, search = ""
    var codingSelection: String?, selected = Set<String>()
    var status: CodingStatusGroupFilter = .all, risk: CodingRiskFilter = .all
    var soc: UInt32?, sort: CodingSortColumn = .source, ascending = true, page = 0
    var auditSelection: ReviewRowID?, auditRisk: AuditRiskFilter = .all,
      mode: AuditViewMode = .rowCheck
    var auditSourceFilename: String? = nil
    var auditUndoBatches: [[ReviewRowID]] = []
  }
  let id = UUID(), openedAt = Date()
  let kind: SessionKind, filename: String, sourceFilename: String?, itemCount: Int,
    dictionary: DictionaryIdentity, session: Session
  var dictionaryVersion: String { dictionary.version }
  var view = ViewState()
  var isDirty: Bool {
    switch session {
    case .coding(let run): return run.unsaved.value
    case .audit(let run): return run.unsaved.value
    }
  }
}

struct TaskShelf {
  private(set) var files: [RecentSessionFile] = []
  private(set) var active: [SessionKind: UUID] = [:]
  private var sequence = 0

  mutating func open(
    _ session: RecentSessionFile.Session, count: Int, dictionary: DictionaryIdentity,
    sourceFilename: String? = nil
  ) throws {
    let kind: SessionKind
    switch session {
    case .coding: kind = .coding
    case .audit: kind = .audit
    }
    if files.count == 5 {
      guard let index = files.lastIndex(where: { !active.values.contains($0.id) && !$0.isDirty })
      else {
        throw CodingError.invalidDecision("近期任务已满，请先保存或导出一份未保存的任务。")
      }
      files.remove(at: index)
    }
    sequence += 1
    let cleanedSource = sourceFilename?.trimmingCharacters(in: .whitespacesAndNewlines)
    let file = RecentSessionFile(
      kind: kind,
      filename: (kind == .coding ? "编码清单 " : "审核清单 ") + String(format: "%02d", sequence),
      sourceFilename: cleanedSource?.isEmpty == false ? cleanedSource : nil,
      itemCount: count, dictionary: dictionary, session: session)
    files.insert(file, at: 0)
    active[kind] = file.id
  }
  mutating func capture(_ kind: SessionKind, _ state: RecentSessionFile.ViewState) {
    if let i = files.firstIndex(where: { $0.id == active[kind] }) { files[i].view = state }
  }
  mutating func close(_ kind: SessionKind) { active[kind] = nil }
  mutating func activate(_ id: UUID) {
    guard let i = files.firstIndex(where: { $0.id == id }) else { return }
    let file = files.remove(at: i)
    files.insert(file, at: 0)
    active[file.kind] = id
  }
}

struct ExportReceipt {
  let kind: SessionKind, directory: URL, formalCount: Int, exceptionCount: Int, queryCount: Int,
    ignoredCount: Int
  let revision: UInt64
}

extension AppState {
  var recentSessionFiles: [RecentSessionFile] { taskShelf.files }
  var auditHasUnsavedEdits: Bool { audit?.unsaved.value == true }
  var hasUnsavedEdits: Bool {
    coding.codingDirty || coding.session?.unsaved.value == true || auditHasUnsavedEdits
      || taskShelf.files.contains(where: \.isDirty)
  }

  func captureView(_ kind: SessionKind) {
    var v = RecentSessionFile.ViewState()
    if kind == .coding {
      v.domain = coding.codingTypeFilter
      v.search = coding.tableSearch
      v.codingSelection = coding.selectedTermID
      v.selected = coding.selectedRowIDs
      v.status = coding.statusGroupFilter
      v.risk = coding.riskFilter
      v.soc = coding.socFilter
      v.sort = coding.sortColumn
      v.ascending = coding.sortAscending
      v.page = coding.currentPage
    } else {
      v.domain = auditDomainFilter
      v.search = auditSearch
      v.auditSelection = auditSelectedRowID
      v.auditRisk = auditRiskFilter
      v.mode = auditViewMode
      v.auditSourceFilename = auditSourceFilename.isEmpty ? nil : auditSourceFilename
      v.auditUndoBatches = auditUndoBatches
    }
    taskShelf.capture(kind, v)
  }

  func installCoding(_ session: CodingSession, count: Int) throws {
    captureView(.coding)
    try taskShelf.open(.coding(session), count: count, dictionary: session.dictionary)
    coding.resetSessionUI()
    coding.session = session
    lastAIBatch = nil
  }

  func resetAudit() {
    audit = nil
    auditRevision &+= 1
    auditSelectedRowID = nil
    auditSearch = ""
    auditDomainFilter = nil
    auditRiskFilter = .all
    auditViewMode = .rowCheck
    auditResolutions = [:]
    auditConsistencyGroups = []
    auditRecodeTarget = nil
    auditError = nil
    auditSourceFilename = ""
    auditLastListingURL = nil
    auditConsistencyFilter = nil
    auditResolvedOnlyFilter = false
    auditPendingDocument = nil
    auditUndoBatches = []
    auditSuggestions.removeAll()
  }

  func closeCurrentCodingSession() {
    captureView(.coding)
    taskShelf.close(.coding)
    coding.cancelColumnMapper()
    coding.resetSessionUI()
    coding.lastListingURL = nil
    lastAIBatch = nil
  }
  func closeCurrentAuditSession() {
    auditTask?.cancel()
    captureView(.audit)
    taskShelf.close(.audit)
    resetAudit()
  }

  func restoreRecentSession(id: UUID) async throws {
    guard let file = taskShelf.files.first(where: { $0.id == id }), let reader = activeReader,
      !isSwitchingRelease, file.dictionary == activeIdentity
    else {
      throw CodingError.invalidDecision("请先切换至该任务使用的词典版本。")
    }
    if taskShelf.active[file.kind] == id { return }
    let v = file.view
    switch file.session {
    case .coding(let session): try await saveBeforeSwitchingBatch(to:session.batchID)
    case .audit(let audit): try await saveBeforeSwitchingBatch(to:audit.session.batchID)
    }
    try await restoreProjectContext(file.session)
    switch file.session {
    case .coding(let session):
      closeCurrentCodingSession()
      taskShelf.activate(id)
      coding.session = session
      coding.lastListingURL = sessionSourceURLs[id]
      await session.updateActiveDictionary(reader)
      guard coding.session === session, activeReader === reader else {
        throw CodingError.superseded
      }
      coding.codingTypeFilter = v.domain
      coding.tableSearch = v.search
      coding.statusGroupFilter = v.status
      coding.riskFilter = v.risk
      coding.socFilter = v.soc
      coding.sortColumn = v.sort
      coding.sortAscending = v.ascending
      await coding.refreshFromSession(reader: reader)
      guard coding.session === session, activeReader === reader else {
        throw CodingError.superseded
      }
      coding.currentPage = v.page
      await coding.loadCurrentPage(language: language)
      guard coding.session === session, activeReader === reader else {
        throw CodingError.superseded
      }
      coding.selectedRowIDs = v.selected.filter(coding.isVisible)
      coding.selectedTermID = v.codingSelection.flatMap { coding.isVisible($0) ? $0 : nil }
      coding.pendingScrollRowID = coding.selectedTermID
      activeTab = .coding
    case .audit(let engine):
      closeCurrentAuditSession()
      taskShelf.activate(id)
      audit = engine
      auditSourceFilename = file.sourceFilename ?? v.auditSourceFilename ?? file.filename
      auditUndoBatches = v.auditUndoBatches
      auditLastListingURL = sessionSourceURLs[id]
      auditDomainFilter = v.domain
      auditRiskFilter = v.auditRisk
      auditSearch = v.search
      auditViewMode = v.mode
      let resolutions = await engine.resolutions
      let groups = await engine.consistency()
      guard audit === engine, activeReader === reader else { throw CodingError.superseded }
      auditResolutions = resolutions
      auditConsistencyGroups = groups
      auditSelectedRowID = v.auditSelection.flatMap { id in
        auditRows(in: .filtered).contains { $0.id == id } ? id : nil
      }
      activeTab = .audit
    }
  }

  func exportAndContinue(kind: SessionKind, to directory: URL, expectedCodingRevision: CodingRevision? = nil) async throws -> ExportReceipt {
    guard !isSwitchingRelease, let reader = activeReader else { throw CodingError.superseded }
    switch kind {
    case .coding:
      guard let session = coding.session, session.dictionary == activeIdentity, !coding.isSuggesting
      else { throw CodingError.superseded }
      let revision = await session.viewRevision
      let bundle = try await session.exportBundle(to: directory, scope: .all, expected:expectedCodingRevision)
      let current = await session.viewRevision
      guard coding.session === session, activeReader === reader, current == revision else {
        throw CodingError.superseded
      }
      await session.markSaved(revision: bundle.revision)
      guard coding.session === session, activeReader === reader, !session.unsaved.value else {
        throw CodingError.superseded
      }
      coding.codingDirty = false
      return ExportReceipt(
        kind: kind, directory: directory, formalCount: bundle.formalCount,
        exceptionCount: bundle.exceptionCount, queryCount: bundle.queryCount,
        ignoredCount: bundle.ignoredCount, revision: bundle.revision)
    case .audit:
      guard let engine = audit, engine.dictionary == activeIdentity else {
        throw CodingError.superseded
      }
      let revision = await engine.editRevision
      let actions = await engine.resolutions
      try await engine.export(to: directory, ids: Set(engine.rows.map(\.id)))
      let current = await engine.editRevision
      guard audit === engine, activeReader === reader, revision == current else {
        throw CodingError.superseded
      }
      let unresolved = engine.rows.filter { $0.risk != .ok && actions[$0.id] == nil }.count
      return ExportReceipt(
        kind: kind, directory: directory, formalCount: engine.rows.count,
        exceptionCount: unresolved, queryCount: actions.values.filter(\.query).count,
        ignoredCount: 0, revision: revision)
    }
  }

  @discardableResult
  func requestAuditAI(rowID: ReviewRowID) async throws -> AIRecommendation? {
    guard isAIConfigured else { return nil }
    guard let engine = audit, engine.dictionary == activeIdentity,
      auditRows(in: .filtered).contains(where: { $0.id == rowID })
    else { throw CodingError.superseded }
    let client = aiClient
    let answer = try await engine.proposeAI(rowID: rowID, client: client)
    guard audit === engine, engine.dictionary == activeIdentity, client === aiClient else {
      throw CodingError.superseded
    }
    auditSuggestions[rowID] = answer
    return answer
  }

  @discardableResult
  func runAIBatchForAttention() async throws -> AIBatchResult {
    guard isAIConfigured else { return .unconfigured }
    guard let session = coding.session, !coding.isSuggesting, let reader = activeReader,
      !isCodingLocked
    else { throw CodingError.superseded }
    let client = aiClient
    let generation = coding.suggestionGeneration
    let startedAt = Date()
    coding.aiBatchStartedAt = startedAt
    coding.lastAIBatchElapsedSeconds = nil
    coding.isSuggesting = true
    coding.supplementingAI = true
    defer {
      if generation == coding.suggestionGeneration {
        coding.isSuggesting = false
        coding.supplementingAI = false
        coding.aiBatchStartedAt = nil
        coding.suggestionProgress = nil
        coding.supplementTask = nil
      }
    }
    let eligibleBefore = await session.aiEligibleIDs
    let task = Task { [weak self] in
      try await session.supplementAI(client, pipeline:self?.candidatePipeline, onBatch: { [weak self] deltas, progress in
        guard let self, self.coding.session === session,
          generation == self.coding.suggestionGeneration, self.activeReader === reader
        else { return }
        self.coding.applyBatch(deltas, progress, reader: reader)
      })
    }
    coding.supplementTask = task
    let result = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    guard coding.session === session, generation == coding.suggestionGeneration,
      activeReader === reader
    else { throw CodingError.superseded }
    coding.lastAIBatchElapsedSeconds = coding.aiBatchProgress?.elapsedSeconds ?? Date().timeIntervalSince(startedAt)
    await coding.refreshTables()
    coding.recordAIBatchOutcome(batch: result, eligibleBefore: eligibleBefore)
    lastAIBatch = result
    showToast(result.message, severity: result.failed == 0 ? .ok : .p2)
    return result
  }
}
