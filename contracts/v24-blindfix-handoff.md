# v2.4 盲测修复交接

基线为 `71620785`。本轮处理 Core、State 和必要的调用适配。以下约定适用于逐行表、去重表、右键和键盘。

## 写入与查看

- 操作开始时在主线程捕获 `coding.revisionToken`、`coding.selectedTable` 及表的 `targetColumnIndex`。令牌含会话 UUID、词典版本与签名、数据修订号。切表或切列后用 `tableRevision` 让 AppKit 刷新。切列等待新表时 `selectedTable` 可为空。
- 用 `OccurrenceKey(sheet:column:row:)` 指向工作表、从零起算的列、原文件行号。逐行操作传 `RowDecisionTarget(key:termID:)`，只读当前列的 `row.coding?.id`，空原话传 nil。勿用 `row.termID`，它是最左非空列的值。
- 一次调用 `appState.applyRowBatch(_:input:expected:)` 提交全部选中位置。成功返回 `changed`、`skippedBlank`、`preservedExceptions`。零更改会抛错。整批只占一个撤销位，按钮绑定 `coding.canUndoRowOverride`。逐行 R/U/A 只认 `focusedKey(for:)`。
- 逐行改码用 `applyRowDecision(termID:input:scope:expected:)`。默认同步同表相同原话，唯一出现时直接改码。去重批量用 `applyUniqueDecision(ids:sheets:overwriteExistingExceptions:input:expected:)`，明确传入用户选择的表和特例处理方式。默认保留特例。改码须填写依据。清除特例恢复表内决定或原有组决定，草稿 v2 可选字段 `inherited` 记录被特例暂时遮盖的决定。
- 树定位与复制取 `coding.displayedRow(id)`。详情取 `session.detail(id:position:sheetName:)`，逐行给位置，去重给当前表或 nil。混合组不提供代表码。存入库只调 `saveCodingDecisionToStore(rowID:)`，不预先采纳。全组含特例或决定不一致时拒绝。
- 列筛选、分流、搜索及下钻使用同一 `rowIndices(filters:sort:buckets:search:termID:)`。下钻可查 `drillPositions`，切表查看同组其他位置，后退调用 `navigateBack()`。去重表渲染 `filteredUniqueRows()`，点击同一列按升序、降序、原序切换。

## 导出与隐私

- 导出前只取一次 `let plan = coding.exportPlan(range)`。按 `plan.rows` 的有效状态计数，交 `plan.scope` 给正式、异常或整包 CSV。逐行筛选限当前表、当前列、可见原行；去重筛选展开当前工作表范围内的命中组。导出期间若修订改变需重新预览。保真 Excel 仍为全簿副本，可能保留原件隐私列。
- 敏感列禁止编码和溯源，跳过索引、筛选值及草稿。AI 只使用核验过列角色的脱敏原话。单条 qwen 与批量均检查模型目录，非驻留路由需一次性确认。回归使用 URLProtocol 桩，未调用实网推理。

## Neon 接续

1. P1-7 用 `CodingState.frozenWidth(container:requested:content:)`，content 取原生列宽和间距。返回 nil 时应切入可横滚布局。1148 pt 容器、802 pt 内容的策略测试已覆盖，实际分栏、拖动、横滚和窄窗可达性仍须 AppKit 验证。
2. P2-1 接原生列宽和滚动回调，按表读写 `columnWidthsBySheet`、`scrollOriginBySheet`。P2-3 用 `facets(for:filters:buckets:search:termID:)`，同步当前分流、搜索和下钻，并在表内去重时按表显示特例计数。
3. 去重批量忽略、质疑请展示工作表范围及覆盖特例选项。P2-5 由窗口层处理末窗关闭与退出取消。请用合成反例 A 实点右键、键盘、切列、下钻返回和树定位，确认原生控件与 State 一致。

## 本地复验

`python3 scripts/sync_tokens.py --check` 与 `swift build` 通过。双版本 MedDRA 29.0 / 29.1 和 8 份隔离 EDC 下，`swift test -c release` 通过 154 项，失败 0，跳过 0。8 份工作簿共 16,642 个非空原话位置、7,412 行审核记录，逐份对账无差异。新增用例见 `V24BlindFixTests` 和 `LLMClientTests`。这些检查覆盖数据处理与状态行为，未执行原生窗口实点验收。
