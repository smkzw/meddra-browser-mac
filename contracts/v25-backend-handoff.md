# MedDRA 2.5 后端交接给 Neon

本次交付范围为 Swift 核心、AppState、设置页测通调用和自动化验证。导航与布局由第二棒实施。对应实测见 [验证记录](v25-validation.md)。

## 导航和状态归属

侧栏顶部放项目切换器。四个主入口依次为词典查阅、快捷编码、项目工作台、决策库，设置保留在底部。工作台在项目总览和全宽批次大表间切换。只用原有 `.coding` 作为工作台路由。旧 `.audit`、快捷键、菜单和旧审核页保留编译兼容，需由前端统一收口。请勿用两个任务页分别保存同一批的编码和审核结果。

`AppState` 在主线程观察。初始化时调用 `try await refreshProjects()`。切换项目用 `selectProject(_:)`，临时工作区传 nil。读取 `projects / selectedProject / projectID / projectDictionaryMismatch / projectBatches / activeBatch / projectQueries`。项目切换会取消正在执行的工作，保留最近任务。词典身份同时比较版本与来源签名。

- 新建或更新用 `saveProject(_:)`，返回新修订的 StudyProject。字段为 `id, studyCode, name, indication, phaseNotes, codingPolicy, boundDictionaryEdition, boundDictionarySignature, archived, createdAt, updatedAt, revision`。归档用更新接口。先调用保存，再选择返回的项目。
- 总览按 `projectBatches` 顺序显示历次切库。编号取 `label`，默认按切库日期生成“YYYY-MM-DD 切库 #N”。`stats.rows` 是工作表物理行数，`positions` 是目标位置数，`uniqueTerms` 是分域去重术语数。不要相加。项目历史汇总 `exports` 和 `projectQueries`，质疑用 `status != .resolved` 筛选未结项。
- 大表必须观察 `coding.session`。临时批次也有 `session.batchID`，此时 `activeBatch` 为空。临时导入不会自动持久化。归档用 `archiveTemporaryBatch(to:cutDate:label:)`。项目内导入生成首版，后续修改、返回总览或切换批次前调用 `saveActiveBatch()`。保存失败要保留当前会话，提示用户核对版本，禁止自动覆盖或丢弃。
- 打开历史批次用 `openBatch(_:original:)`。近期任务优先恢复原会话。冷启动从草稿与审核补充文件恢复，使用原表大表和格式导出前需重选原件，调用 `bindOriginal(url:)`。仅接受指纹、原话、位置、元数据与列组一致的文件。项目不保存整本工作簿。

## 导入和审校

文件解析沿用 ListingParser。确认列映射后调用 `importWorkbench(_:columns:metadata:groups:mode:cutDate:label:)`。默认自动选列。groups 为 `[ColumnReference:[Int]]`，键指向原话列，值为同表的原始编码列号数组。列号从 0 开始。多个域共用无前缀原码列时须让用户明确归属。检测到已填原码进入 `.review`，仅有空白模板进入 `.coding`。手动切换用 `setWorkbenchMode(_:)`。仅含原码的导入走审核入口，编码列只作定位，不推送 AI。

自动识别以选定的目标列及其编码组为准。若文档另有可审核列而本次选择未覆盖，请展示待核对的工作表和列，允许用户调整映射后再导入。实测 EDC 1 和 7 在独立审核路径中有记录，按默认编码目标进入编码态。切换模式本身不会增加未导入的列。

|显示内容|绑定与操作|
|---|---|
|工作表与目标列|沿用 `coding.sheetTables / selectedSheetName / targetColumns / selectedTable / visibleIndices()`，多目标表导出前要求用户逐表选择一个回填目标|
|原表和状态|保留 `SheetRowHandle.cells / coding / termIDs / originalRowNumber / isException`，列键 `raw.0` 等。Excel 行号从 1 开始，勿用排序下标|
|原码|只读 `submitted: AuditRow?`。直接查 `original` 可见原始字段。按角色显示用 `value(for: "submitted.lltCode")`，缺失字段保持空白|
|建议与签核|使用 `proposed / effective`。自动结果不能当作签核。质疑、未确认和单纯建议的有效编码留空。无原话记录的处置查 `try await session.makeCodingAudit().resolutions`|
|列筛选及排序|沿用 `ColumnFilterSpec` 和 `SheetSort`。键取 `SheetTableModel.reviewKeys`，三个前缀 submitted、proposed、effective 各接 lltCode、lltName、ptCode、ptName、socCode、socName，另有 findings 和 findings.risk|
|风险与定位|行上取 `findings`、`submitted?.risk`。逐项呈现中文 reason。ReviewRowID 保留 batch、sheet、row、column、group，`id.key` 对应 OccurrenceKey。质疑台账用 `locateQuery(_:original:)`，原件失联时用 `pendingLocation` 保留待定位项重新绑定|
|审核操作|取 `coding.revisionToken`，提交 `applyReview(ids:lltCode:note:expected:)`。传原码为确认、传其他有效码为改码、传 nil 为质疑。复合改码需依据。P0/P1 不得确认冲突原码。多行处理遇到单行特例须先排除该行。使用 `undoRowOverride()` 整批撤销|
|一致性|读取 `workbenchGroups` 或 `await session.consistency(original:)`。同词异码允许核实后指定编码。同码异词只定位和逐行核实，禁止提供自动统一。保留原始发现供回查|
|质疑|当前批读 `await session.queryLedger`。项目台账为已保存版本。回复用 `recordQueryReply(_:note:)`。处置改变后保存，重新发起质疑保留事件历史|
|切库对比|归档时自动查找同项目同词典且有签核的最近切库。显示 `coding.diffSummary`，沿用现有 Diff 筛选和 `applyInheritedDecisions`，由用户确认后沿用。原话匹配与记录匹配分开提示。外部历史清单仍走 `compareBaseline(url:)`|

## 导出和决策库

医学审核态唯一主按钮为“导出审核 Excel”。调用 `exportClinicalExcel(to:)`，在原表最右侧依次追加复核后 LLT 编码、复核后 LLT 名称、复核后 PT 编码、复核后 PT 名称、复核后主 SOC 编码、复核后主 SOC 名称。保留全部原始列与格式。审核态只写已签核且通过词典校验的结果。保留已有编码态六列和原有 CSV 出口。项目内 Excel 成功后登记回执，历史保存失败单独提示。下拉菜单用 `workbenchCSV(queriesOnly:ids:)` 取得质疑清单或审核报告数据，既有 16 列互通 CSV 仍从原导出接口生成。

`decisionStore` 为当前默认写入库。项目内即 `projectDecisionStore`，临时工作区即 `globalDecisionStore`。列表按用户所选作用域分别读取。推荐查询一次快照，顺序为本批人工与特例、项目、全局、本地规则、AI。项目决定提升用 `promoteDecisionToGlobal(_:replacing:)`。收到 `.conflict(existing:proposed:)` 先并排显示旧码、新码、依据、时间及词典，确认后把完整 existing 原值传回。期间全局值变化会再次冲突。禁止自动提升单行特例。

## AI、诊断与验收边界

- 设置页一次 `probeConnection(onCatalog:)`，目录回调更新模型状态，不再前置第二次目录探测。保持配置代次校验。CMS 的总预算为 30 秒，连接、首片和片间预算分别为 10、15、10 秒。CMS 成功须收到 stop 和可见正文。首片耗时可含推理片段。诊断仅取 `lastProbe` 的阶段、毫秒、尝试次数、可见长度及错误分类。
- 批量沿用 `runBatchSuggestions()` 和 `runAIBatchForAttention()`。CMS 默认 4 × 6，DGX DeepSeek 默认 3 × 8，第一包及长词包上限 6。保留 DeepSeek 的 4 × 6 可配置选项。首次非空结果即时交给主线程，之后按 150 毫秒合并。进度取 `coding.aiBatchProgress`，结束核对 `lastAIBatch`。进度和首片都不能当作有效结果。DeepSeek 本轮首包超过 25 秒，前端保留实际等待时长、取消入口和长等待提示，勿承诺固定响应时间。
- `candidatePipeline` 默认为 nil。未部署、未标定、外发或自定义场景保持关闭。不显示内部阶段名。内网适配器需显式授权、传入当前客户端与对应词典校准值。快速匹配与 AI 建议均不构成人工签核。
- 未实施导航、表格布局、视觉规范、快捷键和实机窗口盲测。设置页 20 连击的实际界面、首个绘制帧、定位高亮、多批切换、未保存退出、外发包零内网访问留给前端和终验。
