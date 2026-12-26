# MedDRA 2.4 后端交接给 Neon

2026-12-26，基于 66036902。当前变更提供 Core、AppState 与测试。表格、菜单、滚动及布局由第二棒实现，旧视图仍保留。

## 工作区与显示

入口仍为 `appState.applyColumnMapping(overrides:metaColumns:)`。本地检索完成即有首份快照，可边看边等 AI。以下字段均在 `appState.coding`。

|字段|用法|
|---|---|
|showUniqueTerms、expandCodingColumns|初始均为 false，逐行、左冻结区 360–400 pt 紧凑双行。展开后六列分开。切换只改变显示。|
|sheetTables、selectedSheetName、selectedTable|保持工作簿顺序。每表单独展示，默认首表。分别保存筛选、排序、滚动与选择位置。|
|targetColumns|键为表名，值为原话列的零起始列号。切换后 await coding.refreshTables()。未选时预览使用映射首列，导出必须显式指定一列。|
|tableRevision、uniqueRows|与表格同批次发布。全工作簿按域和原话去重，有不同状态或代码时显示“多种决定”，隐藏代表码。点击原话用 rows[i].termIDs 反查原行。|
|triageCounts|逐行按当前表当前原话列的非空原话行统计，去重按工作簿唯一原话统计。空原话行保留，单独展示行数。|
|tableFilters、tableSort|以表名为键分别保存 [ColumnFilterSpec] 和 SheetSort。新会话清空。|
|aiBatchProgress|completedUnique、totalUnique、backfilledRows、elapsedSeconds、estimatedRemainingSeconds。ETA 可为空，包完成时更新，间隔至少 150 ms，首尾另发。等待首包可用本地计时器。|

SheetTableModel 提供 sheetName、originalOrderIndex、headerRows、columns、rows。列的 index 从 0 起，title 用于显示，tooltip 与 oid 供完整表头说明。isSensitive 为 true 时仅保留位置和列信息，cells 对应值为空，没有筛选索引。遮蔽这些列并告知用户跳过了哪些列。行的 originalRowNumber 从 1 起，cells 按原始列序读取。coding 为当前目标列的有效摘要，空原话时为 nil。优先取 coding?.id，termID 是最左非空原话的快捷字段。isException 标记独立决定。AI 建议可能带候选名称，只有 status.exportable 才是正式结果。

CodingRowSummary.triage 可取 localConfirmed、aiPending、aiMatched、aiSuggestion、manualAttention、manualAdjusted。中间三类合并为 AI 辅助辨析，保留细分数。人工处理独列。会话提供 triageCounts(unique:sheetName:)、uniqueRows(sheetName:)、effectiveOccurrenceSnapshot(scope:)。去重视图筛选时先在同一原行求交集，再按 id 分组。混合决定应展开复核。

## 类 Excel 筛选与排序

```swift
let filters = [ColumnFilterSpec(columnKey: "raw.3",
                                selectedValues: ["2", "3", ColumnFilterSpec.blank])]
let indices = table.rowIndices(filters: filters, sort: .descending("ptName"),
                               buckets: [.aiPending, .aiSuggestion])
let menu = table.facets(for: "raw.3", filters: filters)
```

原始列用 column.key。编码列用 lltCode、lltName、ptCode、ptName、socCode、socName，另有 term 和 status。sort 为 original、ascending(key)、descending(key)。空串永远最后，同值保留原行序。每列一个 spec，selectedValues 空集表示不限制，同列取并集，跨列取交集。containsText 不区分大小写。FacetQueryResult.values 为 (value,count)，排除当前列条件，空白用 ColumnFilterSpec.blank，显示为“(空白)”。建议在后台对不可变 table 求行下标，以表名、tableRevision 和查询序号丢弃迟到结果。面板搜索与已提交的筛选分开。

## 改码、质疑和审核

```swift
try await appState.applyRowDecision(termID: id, input: change)
try await appState.applyRowDecision(termID: id, input: change,
    scope: .singleRow(sheetName: name, originalRowNumber: number))
try await appState.applyRowDecision(termID: id, input: change,
    scope: .allMatchingInSheet(sheetName: name, termID: id,
                               overwriteExistingExceptions: true))
try await appState.undoRowOverride()
try await appState.startCodingAudit()
```

省略 scope 时同步当前表相同原话，包括筛掉的行，保留单行特例。去重视图先显示受影响的表、行数、独立决定数，显式传表名。不要把屏幕下标当作源行号。相同物理行有多个同 id 目标时拒绝含糊单行写入。人工改码需输入依据。撤销限最近 20 次限定范围编辑。旧 applyCodingDecision 为全域组入口，不能代替上述方法。审核入口从有效逐行结果创建独立审核快照，不会把待核候选当成正式码。

草稿 v2 保存 SHA-256 指纹、原映射、原话和已选元数据、原组决定以及按 Sheet、列、行定位的 overrides。不保存 AI 正文、原文件字节或整表。打开 v2 草稿后用 `try await appState.bindOriginal(url:)` 重新选同一原件，核对指纹、映射和原话位置。v1 可打开、复核、另存草稿与导出 CSV，无可信指纹时不能直接导出原格式 Excel。词典版本或签名不符时禁止正式回写和导出。旧决策库无签名或版本不符的记录仅提示冲突。

## 模型与运行

- 设置页用 `aiClient.probeCatalog().status[id] ?? .unknown`。ModelStatus 为 resident、loaded、onDemandWake、onDemandSwitch、unknown。只读 /models，独立路由忽略 Spark 本地 unloaded。deepseek 仅本机 loaded 自动运行。别名追踪 modelID，缺失、重复、循环均不授权。
- 自动运行要求 AI 开启、密钥可用、存在合格原话且目录确认常驻。其余模型手动调用 `try await appState.runAIBatchForAttention()`，捕获 LLMClient.Failure.confirmation 后用 `appState.handleColdLoadConfirmation { ... }` 重试。确认仅传入本次重试任务。单条使用 requestAI(termID:)。界面错误用 localizedDescription，诊断复制用 Failure.diagnostic 或 lastAIBatch?.diagnostic。
- 批量策略由 `LLMClient` 初始化时的 `batchPolicy: AIBatchPolicy` 指定，首轮、二轮、重试使用同一配置。例如在已选 deepseek 的客户端上传入 `.init(effort: .low, concurrency: 2, batchSize: 20)`。两种模型并发均限制在 2–4，应用总在途上限 4。qwen 默认 3 路 × 15 条，可选 12–15 条。deepseek 默认 2 路 × 20 条，可选 15–20 条。长原话仍缩至 10 条。并发与包大小是后端参数，本轮未新增界面控件。
- 批量思考可显式设为 `.none`、`.low`、`.high`、`.xhigh`。默认 `.automatic` 优先使用已有的模型用户设置。没有显式选择时沿用原批量默认值，DGX qwen 为 none，其他端点的 qwen 与 deepseek 为 low。批量 qwen 的 off 发为 none，deepseek 的 xhigh 对应其原生 max。单条复核独立按用户设置，未选择时两者均为 high。批量和单条的 max_tokens 在 none/off/low 时为 32,768，在 high/xhigh/max 时为 65,536。首字探测仍只请求 32 token。
- 系统提示固定，每条最多 12 个候选，每个只发 LLT 编码、名称、PT 名称。紧凑 JSON 按原 id 校验。批量不再要求理由，AIRecommendation.rationale 可能为空，此时隐藏理由区域。首轮 keyword 在本地检索后重新组包。缺失和无效项拆半，已通过的结果不重发。网关繁忙时退避并降低并发。
- `await session.aiEligibleIDs` 是发包分母。AI 匹配要求现行 LLT、父 PT、主 SOC、置信度至少 0.90 且既有风险规则全部通过。词典验真不代表临床正确。批量统计见 lastAIBatch 的 matched、attention、skipped、failed、firstError 和 metrics，耗时为毫秒。metrics.packetMS 含每次返回的耗时，包括截断、错误和重试。firstTokenMS 只统计实际收到非空答案或推理片段的请求，无首字的请求不填零。truncations 为截断数，requestErrors 为其余请求错误数，validationSplits 为正常响应后因校验未通过触发的拆分次数，splits 为全部拆分次数。取消用 coding.cancelSuggestion()，已验真的会话结果保留。续跑调用 runAIBatchForAttention，避免重新生成本地建议清空 AI 结果。

## Excel 与副出口

`try await appState.exportClinicalExcel(to: newURL)` 需要不存在的新 .xlsx 路径。ExcelExportReceipt 包含 url、sheetCount（编码表数）、codedRows、blankRows、generatedFromText。只追加 LLT 编码、LLT 名称、PT 编码、PT 名称、主 SOC 编码、主 SOC 名称。双行表头第二行写字段标识，纵向合并时延续相邻合并。源工作簿内的敏感列、隐藏表、原有审计或真值列均随原件保留，**输出并未脱敏**。另存前明确提示。排序与筛选不改变导出顺序，原筛选范围不扩展，在 Excel 中排序请选整行。

支持常规 XLSX、CSV、TSV。宏、包签名、受保护表、结构化表对象、列界不明确或超界时停止，不改原件。原有 exportBundle、exportCodedCSV、exportExceptionsCSV 继续单列为副出口，保留 WHODrug 16 字段。Excel 导出不代替保存可恢复草稿。
